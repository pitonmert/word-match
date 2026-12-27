"""Loopback-only API fixture for the iPhone UI tests."""

import json
from copy import deepcopy
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, HTTPServer
from time import sleep, time
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

USER = {"userId": "fixture", "email": "fixture@example.test", "username": "fixture"}
TOPIC = {
    "id": 1, "level": "A1", "topic": "Animals", "introducedWordCount": 0,
    "recognitionWordCount": 0, "wordCount": 2, "isCompleted": False,
}
NEXT_TOPIC = {**TOPIC, "id": 2, "topic": "Colors"}
THIRD_TOPIC = {**TOPIC, "id": 3, "topic": "ArtsAndEntertainment"}
LATE_TOPIC = {**TOPIC, "id": 20, "topic": "Transportation"}
COMPLETED_TOPIC = {**TOPIC, "id": 4, "topic": "EmotionsAndPersonality", "introducedWordCount": 2,
                   "recognitionWordCount": 2, "isCompleted": True}
AUTH_COOKIE = "WordMatch.Auth.Development=fixture"
LONG_PROMPT = "Bir şeyi olabildiğince açık ve anlaşılır bir biçimde ifade etmek"

CHOICE = ("cat", "kedi", ["kedi", "köpek", "kuş", "balık"])
WRITTEN = (LONG_PROMPT, "explain", [])
CAT_ANSWERS = ["cat", "domestic cat", "house cat", "domesticated feline", "domestic short-haired cat"]
CAT_FEEDBACK = ", ".join(CAT_ANSWERS)


class StudyFixture:
    def reset(self, scenario):
        # Each scenario has its own account, while relaunches within a scenario retain the same queue.
        USER.update(userId=str(uuid4()), email="fixture@example.test", username="fixture")
        self.scenario = scenario
        self.topic = LATE_TOPIC if scenario == "late-topic" else TOPIC
        self.signed_in = False
        self.token_number = 0
        self.token = None
        self.antiforgery_rejections = 0
        self.answer_requests = 0
        self.registration_requests = 0
        self.session_reads = 0
        self.takeover_requests = 0
        self.release_requests = 0
        self.review_batches = 0
        self.missed_read = False
        self.unavailable = False
        self.review_availability = None
        self.suspended = {}
        self.last_topic = self.topic
        self.answers_offline = scenario in ("queued", "end-retry", "group-progress")
        self.last_receipt = None
        self.reports = {}
        self.foreign = scenario == "takeover"
        self.next_work = "Review" if scenario in ("card-layout", "review-retry") else "Topic"
        self.start("Topic" if self.foreign else None)

    def start(self, mode):
        self.mode = mode
        self.queued_review = False
        self.session_id = str(uuid4())
        self.completed = False
        self.results = []
        if mode == "Review" or self.scenario in ("retry", "takeover"):
            self.questions = [WRITTEN]
        elif self.scenario == "group-progress":
            self.questions = [CHOICE, ("dog", "köpek", ["köpek", "kedi"]), ("kedi", "cat", []), ("köpek", "dog", [])]
        elif self.scenario == "mixed":
            self.questions = [CHOICE, ("kedi", "cat", []), ("dog", "köpek", ["köpek", "kedi"])]
        elif self.scenario == "consecutive-writing":
            self.questions = [("kedi", CAT_FEEDBACK, []), ("köpek", "dog", []), ("kuş", "bird", []), CHOICE]
        elif self.scenario == "written-alternatives":
            self.questions = [("kedi", CAT_FEEDBACK, []), ("ev kedisi", CAT_FEEDBACK, []), CHOICE]
        elif self.scenario in ("restore", "offline-results", "late-topic", "separate"):
            self.questions = [CHOICE]
        elif self.scenario == "visual":
            self.questions = [CHOICE] * 8
            self.results = [
                {"wordId": index + 1, "dimension": "WrittenRecognition",
                 "prompt": f"Çalışma kelimesi {index + 1}", "correctAnswer": "İngilizce karşılığı",
                 "selectedAnswer": "Başka bir cevap", "outcome": "Correct" if index == 0 else "Wrong",
                 "isIntroduction": True}
                for index in range(7)
            ]
        else:
            self.questions = [CHOICE, WRITTEN]
        self.first_round_count = len(self.questions)
        self.word_ids = [1, 1, 2] if self.scenario == "mixed" and mode == "Topic" else list(range(1, len(self.questions) + 1))
        if self.scenario == "group-progress" and mode == "Topic":
            self.word_ids = [1, 2, 1, 2]
        self.introductions = [True, True, False] if self.scenario == "mixed" and mode == "Topic" else [mode != "Review"] * len(self.questions)

    def switch(self, mode, topic=None):
        key = (mode, topic["id"] if topic else None)
        current_key = (self.mode, self.topic["id"] if self.mode == "Topic" else None)
        if current_key == key and not self.completed:
            return 200
        fields = ("mode", "topic", "session_id", "completed", "results", "questions",
                  "first_round_count", "word_ids", "introductions", "last_receipt", "queued_review")
        if self.mode and not self.completed and not self.queued_review and (self.scenario != "empty-topic" or self.results):
            self.suspended[current_key] = {field: deepcopy(getattr(self, field)) for field in fields}
        saved = self.suspended.pop(key, None)
        if saved:
            for field, value in saved.items():
                setattr(self, field, value)
        else:
            if topic:
                self.topic = topic
            self.start(mode)
            self.last_receipt = None
        if mode == "Topic" and (self.scenario != "empty-topic" or self.results):
            self.last_topic = self.topic
        return 200 if saved else 201

    def overview(self):
        action = None
        if self.mode:
            action = {"kind": "Unavailable" if self.foreign else "Resume",
                      "sessionId": None if self.foreign else self.session_id,
                      "topic": self.topic if self.mode == "Topic" else None}
            if self.scenario == "empty-topic":
                action["hasAnswers"] = bool(self.results)
            if self.completed:
                action["topic"] = NEXT_TOPIC
                action["pendingResults"] = {"topic": self.topic if self.mode == "Topic" else None}
        elif self.next_work == "Topic":
            action = {"kind": "StartTopic", "sessionId": None, "topic": self.topic if self.scenario == "late-topic" else TOPIC}
        topics = [TOPIC]
        if self.scenario == "group-progress":
            topics = [self.topic, NEXT_TOPIC]
        if self.scenario in ("topics", "empty-topic", "card-layout", "late-topic"):
            topics += [NEXT_TOPIC, THIRD_TOPIC]
        if self.scenario == "card-layout":
            topics.append(COMPLETED_TOPIC)
        if self.scenario == "late-topic":
            topics.extend({**TOPIC, "id": index} for index in range(4, 20))
            topics.append(LATE_TOPIC)
        return {
            "curriculumTopic": (self.topic if self.scenario == "late-topic" else TOPIC) if self.next_work == "Topic" else None,
            "curriculumCompleted": self.next_work != "Topic",
            "reviewQuestionCount": int(self.review_availability if self.review_availability is not None else
                                       self.next_work == "Review" or (self.queued_review and not self.completed) or (self.scenario == "separate" and self.mode != "Review")),
            "nextAction": action, "levels": [{"level": "A1", "topics": topics}],
            "homeTopic": self.last_topic if self.scenario in ("topics", "empty-topic") else None,
            "suspendedTopicIds": [topic_id for mode, topic_id in self.suspended if mode == "Topic"],
            "hasSuspendedReview": ("Review", None) in self.suspended,
        }

    def question(self, index=None):
        if index is None:
            index = len(self.results)
        prompt, correct, options = self.questions[index]
        question = {
            "position": index, "wordId": self.word_ids[index],
            "dimension": "WrittenRecognition" if options else "WrittenRecall",
            "kind": "MultipleChoice" if options else "Written",
            "prompt": prompt, "options": options, "isIntroduction": self.introductions[index],
        }
        if self.scenario == "group-progress":
            question.update(groupIndex=0, isRetry=index >= self.first_round_count)
        return question, correct

    def snapshot(self):
        counts = {name: sum(result["outcome"] == outcome for result in self.results)
                  for name, outcome in (("correctCount", "Correct"), ("reviewCount", "Review"), ("wrongCount", "Wrong"))}
        session = {
            "sessionId": self.session_id, "mode": self.mode,
            "status": "Completed" if self.completed else "Active",
            "topic": self.topic if self.mode == "Topic" else None,
            "progress": {"answeredCount": len(self.results), "totalCount": len(self.questions), **counts},
            "question": None if self.completed else self.question()[0],
            "summary": {"canContinue": self.completed and self.scenario in ("study", "takeover", "offline-results", "queued", "separate")
                        and self.mode == "Topic", "results": self.results, "introducedWordCount": 0,
                        "strengthenedWordCount": 0, "nextReviewAtUtc": None, "topicCompleted": False,
                        "reviewQuestionCount": int(self.completed and self.scenario in ("study", "separate") and self.mode == "Topic"),
                        "canContinueTopic": self.completed and self.scenario in ("takeover", "offline-results", "queued", "separate") and self.mode == "Topic"},
        }
        if not self.queued_review and self.scenario in ("group-progress", "end-retry", "end-retry-correct", "mixed", "review-retry", "separate"):
            session["firstRoundQuestionCount"] = self.first_round_count
        if self.scenario in ("group-progress", "queued", "end-retry", "end-retry-correct", "written-alternatives", "mixed", "review-retry", "separate"):
            session["revision"] = str(len(self.results))
            session["questionPackage"] = []
            for index in range(len(self.results), len(self.questions)):
                question, correct = self.question(index)
                options = question["options"]
                session["questionPackage"].append({
                    "question": question, "correctAnswer": correct,
                    "correctIndex": options.index(correct) if options else None,
                    "acceptedAnswers": None if options else CAT_ANSWERS if correct == CAT_FEEDBACK else [correct],
                })
        return session

    def answer(self, payload):
        if self.scenario in ("group-progress", "queued", "end-retry", "end-retry-correct", "mixed", "review-retry", "separate"):
            if self.answers_offline:
                return 503, {}
            if self.last_receipt and payload == self.last_receipt[0]:
                return 200, self.last_receipt[1]
            if payload.get("expectedRevision") != str(len(self.results)):
                return 409, {"code": "study_session_changed"}
        self.answer_requests += 1
        if self.completed:
            return 409, {"message": "Soru artık açık değil."}
        question, correct = self.question()
        if (payload.get("position"), payload.get("wordId")) != (question["position"], question["wordId"]):
            return 409, {"message": "Soru artık açık değil."}
        if self.scenario == "retry" and self.answer_requests == 1:
            self.missed_read = True
            return 503, {}
        index, written = payload.get("selectedIndex"), payload.get("writtenAnswer")
        selected = question["options"][index] if index is not None else written
        accepted = CAT_ANSWERS if correct == CAT_FEEDBACK else [correct]
        matches = selected == correct or (written is not None and " ".join(written.split()).lower() in accepted)
        outcome = "Review" if selected is None else "Correct" if matches else "Wrong"
        self.results.append({"wordId": question["wordId"], "dimension": question["dimension"], "prompt": question["prompt"],
                             "correctAnswer": correct, "selectedAnswer": selected, "outcome": outcome, "isIntroduction": question["isIntroduction"]})
        if self.scenario == "group-progress":
            correct_pairs = {(item["wordId"], item["dimension"]) for item in self.results if item["outcome"] == "Correct"}
            choices = {word for word, dimension in correct_pairs if dimension == "WrittenRecognition"}
            written = {word for word, dimension in correct_pairs if dimension == "WrittenRecall"}
            self.topic = {**self.topic, "recognitionWordCount": len(choices),
                          "writtenRecallWordCount": len(written), "introducedWordCount": len(choices & written)}
        if not self.queued_review and self.scenario in ("group-progress", "end-retry", "end-retry-correct", "mixed", "review-retry", "separate") and outcome != "Correct":
            self.questions.append(self.questions[question["position"]])
            self.word_ids.append(question["wordId"])
            self.introductions.append(question["isIntroduction"])
        if self.scenario == "empty-topic" and self.mode == "Topic":
            self.last_topic = self.topic
        self.completed = len(self.results) == len(self.questions)
        if self.scenario == "retry":
            return 503, {}
        receipt = {"outcome": outcome, "selectedIndex": index, "writtenAnswer": written,
                   "correctAnswer": correct, "correctIndex": question["options"].index(correct) if question["options"] else None,
                   "isComplete": self.completed, "session": self.snapshot()}
        if self.scenario in ("group-progress", "queued", "end-retry", "end-retry-correct", "mixed", "review-retry", "separate"):
            if self.scenario == "queued":
                receipt["session"].pop("questionPackage")
            self.last_receipt = (payload, receipt)
            if self.answer_requests == 1:
                return 503, {}
        return 200, receipt


fixture = StudyFixture()
fixture.reset("study")


class Handler(BaseHTTPRequestHandler):
    @property
    def route(self):
        return urlsplit(self.path).path

    def reply(self, status, body=None, cookie=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(data)

    def is_signed_in(self):
        cookies = self.headers.get("Cookie", "").split("; ")
        return fixture.signed_in and AUTH_COOKIE in cookies

    def do_GET(self):
        if self.route == "/__test/state":
            self.reply(200, {"answers": fixture.answer_requests, "reviewBatches": fixture.review_batches, "takeovers": fixture.takeover_requests,
                             "releases": fixture.release_requests, "sessionReads": fixture.session_reads,
                             "antiforgeryRequests": fixture.token_number,
                             "antiforgeryRejections": fixture.antiforgery_rejections,
                             "registrations": fixture.registration_requests})
        elif self.route == "/__test/reports":
            self.reply(200, list(fixture.reports.values()))
        elif self.route == "/api/auth/antiforgery":
            fixture.token_number += 1
            fixture.token = f"fixture-token-{fixture.token_number}"
            self.reply(200, {"token": fixture.token})
        elif not self.is_signed_in():
            self.reply(401)
        elif self.route == "/api/auth/session":
            self.reply(200, USER)
        elif self.route == "/api/words":
            self.reply(200, [
                {"id": 1, "english": "cat", "turkishTranslations": ["kedi"], "partOfSpeech": "Noun",
                 "level": "A1", "topic": "Animals"},
                {"id": 2, "english": "go", "turkishTranslations": ["gitmek"], "partOfSpeech": "Verb",
                 "level": "A2", "topic": "Actions", "pastSimple": "went", "pastParticiple": "gone"},
            ])
        elif self.route == "/api/study":
            if fixture.scenario == "group-progress" and fixture.mode and fixture.answers_offline:
                sleep(5)
            if fixture.unavailable:
                self.reply(503)
            else:
                self.reply(200, fixture.overview())
        elif self.route.lower() == f"/api/study-sessions/{fixture.session_id}" and fixture.mode and not fixture.foreign:
            fixture.session_reads += 1
            if fixture.missed_read:
                fixture.missed_read = False
                self.reply(503)
            else:
                self.reply(200, fixture.snapshot())
        else:
            self.reply(404)

    def do_POST(self):
        size = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(size)) if size else {}
        if self.route == "/__test/reset":
            fixture.reset(body["scenario"])
            return self.reply(204)
        if self.route == "/__test/review-availability":
            fixture.review_availability = body["available"] == "true"
            return self.reply(204)
        if self.route == "/__test/owner":
            fixture.foreign = True
            return self.reply(204)
        if self.route == "/__test/expire":
            fixture.signed_in = False
            fixture.token = None
            return self.reply(204)
        if self.route == "/__test/invalidate-antiforgery":
            fixture.token = None
            return self.reply(204)
        if self.route == "/__test/disconnect":
            fixture.unavailable = True
            return self.reply(204)
        if self.route == "/__test/reconnect":
            fixture.unavailable = False
            fixture.answers_offline = False
            return self.reply(204)
        if not self.validate_token():
            return
        if self.route == "/api/auth/register":
            fixture.registration_requests += 1
            if body.get("username") == "fixture":
                return self.reply(400, {"errors": {"DuplicateUserName": ["'fixture' kullanıcı adı zaten kullanılıyor."]}})
            if body.get("email") != "learner@example.test" or body.get("username") != "learner" or body.get("password") != "Valid123":
                return self.reply(400, {"errors": {"password": ["Kayıt bilgileri geçersiz."]}})
            USER.update(email=body["email"], username=body["username"])
            fixture.signed_in = True
            fixture.token = None
            expires = formatdate(time() + 3600, usegmt=True)
            return self.reply(200, USER, f"{AUTH_COOKIE}; Path=/; HttpOnly; Expires={expires}")
        if self.route == "/api/auth/login":
            if body != {"identifier": "fixture", "password": "fixture-password"}:
                return self.reply(401)
            fixture.signed_in = True
            fixture.token = None
            expires = formatdate(time() + 3600, usegmt=True)
            return self.reply(200, USER, f"{AUTH_COOKIE}; Path=/; HttpOnly; Expires={expires}")
        if not self.is_signed_in():
            return self.reply(401)
        root = "/api/study-sessions"
        current = f"{root}/{fixture.session_id}"
        path = self.route.lower().rstrip("/")
        if path == f"{root}/takeover" and fixture.mode:
            fixture.foreign = False
            fixture.takeover_requests += 1
            self.reply(200, fixture.snapshot())
        elif fixture.foreign:
            self.reply(409, {"code": "study_session_owned_by_another_device"})
        elif path == f"{root}/continue" and not fixture.mode and fixture.next_work == "Topic":
            fixture.start("Topic")
            self.reply(201, fixture.snapshot())
        elif path == root and body.get("mode") == "Topic" and fixture.scenario in ("topics", "empty-topic"):
            topic = next(topic for topic in (TOPIC, NEXT_TOPIC, THIRD_TOPIC) if topic["id"] == body["curriculumTopicId"])
            status = fixture.switch("Topic", topic)
            self.reply(status, fixture.snapshot())
        elif path == root and body.get("mode") == "Review" and (batch_id := parse_qs(urlsplit(self.path).query).get("reviewBatchId", [None])[0]):
            if batch_id.casefold() == fixture.session_id:
                return self.reply(200, fixture.snapshot())
            if fixture.mode == "Topic" and not fixture.completed:
                fields = ("mode", "topic", "session_id", "completed", "results", "questions",
                          "first_round_count", "word_ids", "introductions", "last_receipt", "queued_review")
                fixture.suspended[("Topic", fixture.topic["id"])] = {
                    field: deepcopy(getattr(fixture, field)) for field in fields
                }
            fixture.start("Review")
            fixture.session_id = batch_id.casefold()
            fixture.queued_review = True
            fixture.review_batches += 1
            fixture.last_receipt = None
            fixture.next_work = "Topic" if fixture.scenario in ("separate", "topics") else None
            self.reply(201, fixture.snapshot())
        elif path == root and body.get("mode") == "Review" and fixture.scenario in ("topics", "empty-topic"):
            self.reply(fixture.switch("Review"), fixture.snapshot())
        elif path == root and body.get("mode") == "Review" and not fixture.mode and (fixture.next_work == "Review" or fixture.scenario == "separate"):
            fixture.start("Review")
            fixture.next_work = "Topic" if fixture.scenario == "separate" else None
            self.reply(201, fixture.snapshot())
        elif path == f"{current}/answers" and fixture.mode:
            self.reply(*fixture.answer(body))
        elif path == f"{current}/reports" and fixture.mode:
            if fixture.answers_offline:
                return self.reply(503)
            position = body["position"]
            if position >= len(fixture.questions) or (body.get("outcome") and position >= len(fixture.results)):
                return self.reply(409, {"code": "study_report_waiting_for_question"})
            fixture.reports.setdefault(position, body)
            self.reply(204)
        elif path == f"{current}/deferrals" and fixture.mode and not fixture.completed:
            if body != {"dimension": "WrittenRecall"}:
                return self.reply(400)
            fixture.questions = fixture.questions[:len(fixture.results)]
            fixture.completed = True
            self.reply(200, fixture.snapshot())
        elif path == f"{current}/continue" and fixture.mode and fixture.completed:
            mode = parse_qs(urlsplit(self.path).query).get("nextMode", ["Review"])[0] if fixture.scenario == "separate" else "Review"
            fixture.start(mode)
            fixture.next_work = "Topic" if fixture.scenario == "separate" else None
            if fixture.scenario == "study":
                self.reply(503)
            else:
                self.reply(201, fixture.snapshot())
        else:
            self.reply(404)

    def do_DELETE(self):
        if not self.validate_token():
            return
        if not self.is_signed_in():
            return self.reply(401)
        if self.route.lower() != f"/api/study-sessions/{fixture.session_id}" or not fixture.completed:
            return self.reply(404)
        if fixture.scenario == "offline-results":
            fixture.unavailable = True
            return self.reply(503)
        fixture.release_requests += 1
        was_topic = fixture.mode == "Topic"
        fixture.mode = None
        fixture.next_work = "Review" if fixture.scenario == "restore" or (fixture.scenario == "study" and was_topic) else "Topic" if fixture.scenario == "separate" else None
        if fixture.scenario == "separate":
            fixture.review_availability = was_topic
        self.reply(503 if fixture.scenario == "restore" else 204)

    def validate_token(self):
        if fixture.token is None or fixture.token != self.headers.get("X-XSRF-TOKEN"):
            fixture.antiforgery_rejections += 1
            self.reply(400, {"message": "İstek doğrulama anahtarı eksik veya geçersiz."})
            return False
        return True


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 5165), Handler).serve_forever()
