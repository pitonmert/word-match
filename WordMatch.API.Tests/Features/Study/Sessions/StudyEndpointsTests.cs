using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using WordMatch.API.Data;
using WordMatch.API.Features.Study;
using WordMatch.API.Features.Words;
using WordMatch.API.Tests.Infrastructure;

namespace WordMatch.API.Tests.Features.Study.Sessions;

public class StudyEndpointsTests(WordMatchApiFactory factory) : IClassFixture<WordMatchApiFactory>
{
    private static int _clientNumber;

    [Fact]
    public async Task WholeTopicFinishesRetriesBeforeAdvancingAndKeepsFirstAttempts()
    {
        IAsyncLifetime isolated = new WordMatchApiFactory();
        await isolated.InitializeAsync();
        try
        {
            await CheckWholeTopicAsync((WordMatchApiFactory)isolated);
        }
        finally
        {
            await isolated.DisposeAsync();
        }
    }

    private async Task CheckWholeTopicAsync(WordMatchApiFactory isolated)
    {
        using var client = isolated.CreateClient();
        await RegisterAsync(client);
        await using var scope = isolated.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var topic = new CurriculumTopic { Level = WordLevel.B2, Topic = WordTopic.General, SortOrder = 1 };
        for (var index = 1; index <= 10; index++)
        {
            topic.Words.Add(new CurriculumTopicWord
            {
                SortOrder = index,
                Word = new Word
                {
                    English = $"groupword{index}", TurkishTranslations = [$"grup{index}"],
                    Level = topic.Level, Topic = topic.Topic, PartOfSpeech = WordPartOfSpeech.Noun,
                },
            });
        }
        db.CurriculumTopics.Add(topic);
        await db.SaveChangesAsync();

        const string options = "?questionPackage=1&endOfSessionRetry=1&separateReview=1&reviewQueue=1&wholeTopic=1";
        var session = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions" + options,
            new { mode = "Topic", curriculumTopicId = topic.Id }));
        var url = $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}";
        for (var index = 0; index < 23; index++)
        {
            var item = session.GetProperty("questionPackage")[0];
            var question = item.GetProperty("question");
            var position = question.GetProperty("position").GetInt32();
            Assert.Equal(index < 13 ? 0 : 1, question.GetProperty("groupIndex").GetInt32());
            Assert.Equal(index is >= 10 and < 13, question.GetProperty("isRetry").GetBoolean());
            if (index == 5)
            {
                Assert.Equal(3, session.GetProperty("topic").GetProperty("recognitionWordCount").GetInt32());
                Assert.Equal(0, session.GetProperty("topic").GetProperty("writtenRecallWordCount").GetInt32());
            }
            if (index == 10)
                Assert.Equal(3, session.GetProperty("topic").GetProperty("introducedWordCount").GetInt32());
            if (index == 13)
                Assert.Equal(5, session.GetProperty("topic").GetProperty("introducedWordCount").GetInt32());
            var choice = item.GetProperty("correctIndex");
            var reveal = index == 1;
            var wrong = index is 0 or 10;
            var answer = new
            {
                position,
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex = reveal || choice.ValueKind == JsonValueKind.Null ? (int?)null
                    : wrong ? (choice.GetInt32() + 1) % question.GetProperty("options").GetArrayLength()
                    : choice.GetInt32(),
                writtenAnswer = choice.ValueKind == JsonValueKind.Null
                    ? item.GetProperty("acceptedAnswers")[0].GetString() : null,
                expectedRevision = session.GetProperty("revision").GetString(),
            };
            var receipt = await ReadJsonAsync(await PostAsync(client, url + "/answers" + options, answer));
            Assert.Equal(index == 22, receipt.GetProperty("isComplete").GetBoolean());
            session = receipt.GetProperty("session");
            if (index == 10)
                session = await client.GetFromJsonAsync<JsonElement>(url + options);
        }
        Assert.Equal(10, session.GetProperty("topic").GetProperty("introducedWordCount").GetInt32());
        Assert.Equal(10, session.GetProperty("topic").GetProperty("writtenRecallWordCount").GetInt32());
        Assert.Equal(20, session.GetProperty("summary").GetProperty("results").GetArrayLength());
    }

    [Fact]
    public async Task OverviewRequiresAuthenticationAndStartsAtTheFirstCurriculumTopic()
    {
        using var anonymous = CreateClient();
        Assert.Equal(
            HttpStatusCode.Unauthorized,
            (await anonymous.GetAsync("/api/study")).StatusCode
        );

        using var client = CreateClient();
        await RegisterAsync(client);
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        var currentTopic = overview.GetProperty("curriculumTopic");

        Assert.Equal("A1", currentTopic.GetProperty("level").GetString());
        Assert.Equal("TechnologyAndMedia", currentTopic.GetProperty("topic").GetString());
        Assert.Equal(0, currentTopic.GetProperty("introducedWordCount").GetInt32());
        Assert.Equal(0, currentTopic.GetProperty("recognitionWordCount").GetInt32());
        Assert.Equal(4, currentTopic.GetProperty("wordCount").GetInt32());
        Assert.False(currentTopic.GetProperty("isCompleted").GetBoolean());
        Assert.False(overview.GetProperty("curriculumCompleted").GetBoolean());
    }

    [Fact]
    public async Task TopicOrderComesFromCurriculumDataNotTheTopicName()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        var topics = GetTopics(overview).Select(GetTopicName).ToArray();

        Assert.Equal(WordMatchApiFactory.TopicOrder.Select(item => item.ToString()), topics);
        Assert.NotEqual(topics.Order(StringComparer.Ordinal), topics);
    }

    [Fact]
    public async Task StartCreatesThenResumesTheSameTopicWithoutLeakingAnswers()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var first = await PostAsync(client, "/api/study-sessions", new { mode = "Topic" });
        var firstBody = await ReadJsonAsync(first);
        var resumed = await PostAsync(client, "/api/study-sessions", new { mode = "Topic" });
        var resumedBody = await ReadJsonAsync(resumed);
        var question = firstBody.GetProperty("question");

        Assert.Equal(HttpStatusCode.Created, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, resumed.StatusCode);
        Assert.Equal(
            firstBody.GetProperty("sessionId").GetGuid(),
            resumedBody.GetProperty("sessionId").GetGuid()
        );
        Assert.Equal("Topic", firstBody.GetProperty("mode").GetString());
        // The first curriculum topic holds four words, each asked in the two
        // written directions of its learning group.
        Assert.Equal(8, firstBody.GetProperty("progress").GetProperty("totalCount").GetInt32());
        Assert.True(question.GetProperty("isIntroduction").GetBoolean());
        Assert.False(question.TryGetProperty("correctIndex", out _));
        Assert.False(question.TryGetProperty("acceptedAnswers", out _));
    }

    [Fact]
    public async Task RecognitionProgressAppearsBeforeEveryWordIsCompleted()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);

        while (
            session.GetProperty("question").GetProperty("dimension").GetString()
            == "WrittenRecognition"
        )
            session = await AnswerUnknownAndReadSessionAsync(client, session);

        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        var topic = overview.GetProperty("curriculumTopic");

        Assert.Equal(0, topic.GetProperty("introducedWordCount").GetInt32());
        Assert.Equal(4, topic.GetProperty("recognitionWordCount").GetInt32());
        Assert.Equal(4, topic.GetProperty("wordCount").GetInt32());
    }

    [Fact]
    public async Task TopicSessionOnlyIntroducesTheSelectedTopicsWords()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var sessionId = session.GetProperty("sessionId").GetGuid();
        var questions = await db
            .StudySessionQuestions.Include(item => item.Word)
            .Where(item => item.StudySessionId == sessionId)
            .ToListAsync();

        Assert.Equal(8, questions.Count);
        Assert.All(questions, item => Assert.True(item.IsIntroduction));
        Assert.Equal(
            4,
            questions.Count(item => item.Dimension == VocabularyMasteryDimension.WrittenRecognition)
        );
        Assert.Equal(
            4,
            questions.Count(item => item.Dimension == VocabularyMasteryDimension.WrittenRecall)
        );
        Assert.All(
            questions,
            item =>
                Assert.Equal(
                    WordMatch.API.Features.Words.WordTopic.TechnologyAndMedia,
                    item.Word.Topic
                )
        );
    }

    [Fact]
    public async Task ManuallyChosenTopicIntroductionIsSharedWithCurriculumProgress()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        var animalsTopicId = GetTopicId(overview, "Animals");

        var chosen = await StartTopicAsync(client, animalsTopicId);
        var chosenWordId = chosen.GetProperty("question").GetProperty("wordId").GetInt32();
        Assert.Equal("Animals", chosen.GetProperty("topic").GetProperty("topic").GetString());
        var completed = chosen;
        while (completed.GetProperty("status").GetString() == "Active")
            completed = await AnswerUnknownAndReadSessionAsync(client, completed);

        // Choosing a topic ahead of schedule does not move the curriculum
        // pointer, but completing both written directions is shared by every
        // view of that topic.
        var afterOverview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.Equal(
            "TechnologyAndMedia",
            afterOverview.GetProperty("curriculumTopic").GetProperty("topic").GetString()
        );
        Assert.True(
            GetTopics(afterOverview)
                .Single(item => GetTopicName(item) == "Animals")
                .GetProperty("isCompleted")
                .GetBoolean()
        );

        // Reaching that topic later never re-introduces the same word.
        var replay = await PostAsync(
            client,
            "/api/study-sessions",
            new { mode = "Topic", curriculumTopicId = animalsTopicId }
        );
        Assert.Equal(HttpStatusCode.Conflict, replay.StatusCode);

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.Equal(
            1,
            await db.UserWordIntroductions.CountAsync(item =>
                item.User.Email == email && item.WordId == chosenWordId
            )
        );
    }

    [Fact]
    public async Task CompletingEveryTopicWordCompletesTheTopicAndAdvancesTheCurriculum()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var current = await StartTopicAsync(client);

        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        var summary = current.GetProperty("summary");
        Assert.True(summary.GetProperty("topicCompleted").GetBoolean());
        Assert.Equal(4, summary.GetProperty("introducedWordCount").GetInt32());
        Assert.True(current.GetProperty("topic").GetProperty("isCompleted").GetBoolean());

        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.Equal(
            "JobsAndWork",
            overview.GetProperty("curriculumTopic").GetProperty("topic").GetString()
        );
    }

    [Fact]
    public async Task AnswerResponseUsesSelectedAnswerToMatchTheStudyClientContract()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);

        await AnswerUnknownAsync(client, session);
        var current = await client.GetFromJsonAsync<JsonElement>(
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}"
        );
        var result = current.GetProperty("summary").GetProperty("results")[0];

        Assert.True(result.TryGetProperty("selectedAnswer", out _));
        Assert.False(result.TryGetProperty("givenAnswer", out _));
    }

    [Fact]
    public async Task ReviewSessionSpansTopicsIsCappedAndCarriesNoIntroductions()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);

        // Introduce two topics so the review pool can draw from both.
        var current = await StartTopicAsync(client);
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);
        current = await StartTopicAsync(client);
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        await MakeMasteryDueAsync(email);

        var review = await StartReviewAsync(client);
        var total = review.GetProperty("progress").GetProperty("totalCount").GetInt32();

        Assert.Equal("Review", review.GetProperty("mode").GetString());
        Assert.Equal(JsonValueKind.Null, review.GetProperty("topic").ValueKind);
        Assert.InRange(total, 1, StudyPlanner.ReviewSessionSize);
        Assert.False(review.GetProperty("question").GetProperty("isIntroduction").GetBoolean());

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var sessionId = review.GetProperty("sessionId").GetGuid();
        var topics = await db
            .StudySessionQuestions.Include(item => item.Word)
            .Where(item => item.StudySessionId == sessionId)
            .Select(item => item.Word.Topic)
            .Distinct()
            .ToListAsync();

        Assert.True(topics.Count > 1, "review session should be able to span topics");
    }

    [Fact]
    public async Task ContinueStartsTheNextTopicEvenWhenReviewIsDue()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var current = await StartTopicAsync(client);
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        await MakeMasteryDueAsync(email);

        var response = await PostAsync(client, "/api/study-sessions/continue", new { });
        var continued = await ReadJsonAsync(response);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.Equal("Topic", continued.GetProperty("mode").GetString());
        Assert.Equal(
            "JobsAndWork",
            continued.GetProperty("topic").GetProperty("topic").GetString()
        );
    }

    [Fact]
    public async Task CompletedWorkContinuesThroughReviewBeforeTheNextTopic()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var completedTopic = await StartTopicAsync(client);
        while (completedTopic.GetProperty("status").GetString() == "Active")
            completedTopic = await AnswerUnknownAndReadSessionAsync(client, completedTopic);

        await MakeMasteryDueAsync(email);

        var reviewResponse = await PostAsync(
            client,
            $"/api/study-sessions/{completedTopic.GetProperty("sessionId").GetGuid()}/continue",
            new { }
        );
        var review = await ReadJsonAsync(reviewResponse);

        Assert.Equal(HttpStatusCode.Created, reviewResponse.StatusCode);
        Assert.Equal("Review", review.GetProperty("mode").GetString());

        await using (var scope = factory.Services.CreateAsyncScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
            var persistedReview = await db.StudySessions.FindAsync(
                review.GetProperty("sessionId").GetGuid()
            );
            Assert.NotNull(persistedReview);
            Assert.Equal(
                completedTopic.GetProperty("topic").GetProperty("id").GetInt32(),
                persistedReview.ReturnToCurriculumTopicId
            );
        }

        while (review.GetProperty("status").GetString() == "Active")
            review = await AnswerUnknownAndReadSessionAsync(client, review);

        var nextTopicResponse = await PostAsync(
            client,
            $"/api/study-sessions/{review.GetProperty("sessionId").GetGuid()}/continue",
            new { }
        );
        var nextTopic = await ReadJsonAsync(nextTopicResponse);

        Assert.Equal(HttpStatusCode.Created, nextTopicResponse.StatusCode);
        Assert.Equal("Topic", nextTopic.GetProperty("mode").GetString());
        Assert.Equal(
            "JobsAndWork",
            nextTopic.GetProperty("topic").GetProperty("topic").GetString()
        );
    }

    [Fact]
    public async Task CompletedWorkContinuesToTheNextTopicWhenNothingIsDue()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var completedTopic = await StartTopicAsync(client);
        while (completedTopic.GetProperty("status").GetString() == "Active")
            completedTopic = await AnswerUnknownAndReadSessionAsync(client, completedTopic);

        var response = await PostAsync(
            client,
            $"/api/study-sessions/{completedTopic.GetProperty("sessionId").GetGuid()}/continue",
            new { }
        );
        var nextTopic = await ReadJsonAsync(response);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.Equal("Topic", nextTopic.GetProperty("mode").GetString());
        Assert.Equal(
            "JobsAndWork",
            nextTopic.GetProperty("topic").GetProperty("topic").GetString()
        );
    }

    [Fact]
    public async Task CompletedResultsReserveContinuationForTheirOwningDevice()
    {
        using var firstDevice = CreateClient();
        var email = await RegisterAsync(firstDevice);
        var completed = await StartTopicAsync(firstDevice);
        while (completed.GetProperty("status").GetString() == "Active")
            completed = await AnswerUnknownAndReadSessionAsync(firstDevice, completed);

        var ownerOverview = await firstDevice.GetFromJsonAsync<JsonElement>("/api/study");
        var ownerAction = ownerOverview.GetProperty("nextAction");
        Assert.Equal("Resume", ownerAction.GetProperty("kind").GetString());
        Assert.Equal(
            completed.GetProperty("sessionId").GetGuid(),
            ownerAction.GetProperty("sessionId").GetGuid()
        );
        Assert.Equal("JobsAndWork", GetTopicName(ownerAction.GetProperty("topic")));
        Assert.Equal(
            "TechnologyAndMedia",
            GetTopicName(ownerAction.GetProperty("pendingResults").GetProperty("topic"))
        );

        using var secondDevice = CreateClient();
        await LoginAsync(secondDevice, email);

        var secondOverview = await secondDevice.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.Equal(
            "Unavailable",
            secondOverview.GetProperty("nextAction").GetProperty("kind").GetString()
        );

        using var competingStart = await PostAsync(
            secondDevice,
            "/api/study-sessions",
            new { mode = "Topic" }
        );
        Assert.Equal(HttpStatusCode.Conflict, competingStart.StatusCode);
        var conflict = await ReadJsonAsync(competingStart);
        Assert.Equal(
            "study_session_owned_by_another_device",
            conflict.GetProperty("code").GetString()
        );

        var takeover = await PostAsync(secondDevice, "/api/study-sessions/takeover", new { });
        Assert.Equal(HttpStatusCode.OK, takeover.StatusCode);
        var takenOverResults = await ReadJsonAsync(takeover);
        Assert.Equal("Completed", takenOverResults.GetProperty("status").GetString());
        Assert.Equal(
            completed.GetProperty("sessionId").GetGuid(),
            takenOverResults.GetProperty("sessionId").GetGuid()
        );

        var oldOwnerContinuation = await PostAsync(
            firstDevice,
            $"/api/study-sessions/{completed.GetProperty("sessionId").GetGuid()}/continue",
            new { }
        );
        Assert.Equal(HttpStatusCode.Conflict, oldOwnerContinuation.StatusCode);
        var oldOwnerConflict = await ReadJsonAsync(oldOwnerContinuation);
        Assert.Equal(
            "study_session_owned_by_another_device",
            oldOwnerConflict.GetProperty("code").GetString()
        );

        var continuation = await PostAsync(
            secondDevice,
            $"/api/study-sessions/{completed.GetProperty("sessionId").GetGuid()}/continue",
            new { }
        );
        Assert.Equal(HttpStatusCode.Created, continuation.StatusCode);
    }

    [Fact]
    public async Task ReturningHomeFromCompletedResultsReleasesTheirContinuation()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var completed = await StartTopicAsync(client);
        while (completed.GetProperty("status").GetString() == "Active")
            completed = await AnswerUnknownAndReadSessionAsync(client, completed);

        var sessionId = completed.GetProperty("sessionId").GetGuid();
        var leave = await DeleteAsync(client, $"/api/study-sessions/{sessionId}");
        var restarted = await PostAsync(client, "/api/study-sessions", new { mode = "Topic" });

        Assert.Equal(HttpStatusCode.NoContent, leave.StatusCode);
        Assert.Equal(HttpStatusCode.Created, restarted.StatusCode);
    }

    [Fact]
    public async Task ContinueLeavesAnActiveReviewAndStartsTheCurrentTopic()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var current = await StartTopicAsync(client);
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        await MakeMasteryDueAsync(email);
        var review = await StartReviewAsync(client);

        var response = await PostAsync(client, "/api/study-sessions/continue", new { });
        var topicSession = await ReadJsonAsync(response);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.Equal("Topic", topicSession.GetProperty("mode").GetString());
        Assert.Equal(
            "JobsAndWork",
            topicSession.GetProperty("topic").GetProperty("topic").GetString()
        );

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var savedReview = await db.StudySessions.FindAsync(
            review.GetProperty("sessionId").GetGuid()
        );
        Assert.NotNull(savedReview);
        Assert.Equal(StudySessionStatus.Abandoned, savedReview.Status);
    }

    [Fact]
    public async Task ReviewCountIncludesOnlyDueAnsweredDimensions()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var current = await StartTopicAsync(client);
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        var summaryCount = current
            .GetProperty("summary")
            .GetProperty("reviewQuestionCount")
            .GetInt32();
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");

        // Nothing is due yet, so a direction that was never answered is not
        // silently introduced through the review queue.
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var now = DateTimeOffset.UtcNow;
        Assert.False(
            await db.UserWordMastery.AnyAsync(item =>
                item.User.Email == email && item.NextReviewAtUtc <= now
            )
        );
        Assert.Equal(0, summaryCount);
        Assert.Equal(0, overview.GetProperty("reviewQuestionCount").GetInt32());

        await MakeMasteryDueAsync(email);
        overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.InRange(
            overview.GetProperty("reviewQuestionCount").GetInt32(),
            1,
            StudyPlanner.ReviewSessionSize
        );
    }

    [Fact]
    public async Task ReviewSessionRejectsATopicSelection()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var response = await PostAsync(
            client,
            "/api/study-sessions",
            new { mode = "Review", curriculumTopicId = 1 }
        );

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
    }

    [Fact]
    public async Task ReviewSessionWithNothingToRepeatReturnsConflict()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var response = await PostAsync(client, "/api/study-sessions", new { mode = "Review" });

        Assert.Equal(HttpStatusCode.Conflict, response.StatusCode);
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.Equal(
            "StartTopic",
            overview.GetProperty("nextAction").GetProperty("kind").GetString()
        );
    }

    [Fact]
    public async Task ReviewSessionIsUnavailableUntilATopicIsCompleted()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);

        var activeTopicSession = await StartTopicAsync(client);
        var blockedWhileActive = await PostAsync(
            client,
            "/api/study-sessions",
            new { mode = "Review" }
        );
        Assert.Equal(HttpStatusCode.Conflict, blockedWhileActive.StatusCode);

        var current = activeTopicSession;
        while (current.GetProperty("status").GetString() == "Active")
            current = await AnswerUnknownAndReadSessionAsync(client, current);

        await MakeMasteryDueAsync(email);
        var review = await StartReviewAsync(client);
        Assert.Equal("Review", review.GetProperty("mode").GetString());
    }

    [Fact]
    public async Task UnknownTopicSelectionReturnsNotFound()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var response = await PostAsync(
            client,
            "/api/study-sessions",
            new { mode = "Topic", curriculumTopicId = 999_999 }
        );

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    [Fact]
    public async Task DeferringASkillEndsTheCurrentSessionWithoutRecordingAnything()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        var sessionId = session.GetProperty("sessionId").GetGuid();
        // Answer one question so there is mastery state that must stay frozen.
        var afterAnswer = await AnswerUnknownAndReadSessionAsync(client, session);
        var before = await ReadMasterySnapshotAsync(email);

        var response = await PostAsync(
            client,
            $"/api/study-sessions/{sessionId}/deferrals",
            new { dimension = "WrittenRecall" }
        );
        var deferred = await ReadJsonAsync(response);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("Completed", deferred.GetProperty("status").GetString());
        Assert.Equal(
            afterAnswer.GetProperty("progress").GetProperty("answeredCount").GetInt32(),
            deferred.GetProperty("progress").GetProperty("answeredCount").GetInt32()
        );

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var pause = await db.UserStudySkillPauses.SingleAsync(item =>
            item.User.Email == email && item.Dimension == VocabularyMasteryDimension.WrittenRecall
        );
        Assert.InRange(
            pause.DeferredUntilUtc,
            DateTimeOffset.UtcNow.AddMinutes(9),
            DateTimeOffset.UtcNow.AddMinutes(11)
        );
        var questions = await db
            .StudySessionQuestions.Where(item => item.StudySessionId == sessionId)
            .ToListAsync();

        // Nothing beyond the single answered question was recorded. The next
        // session—not this snapshot—will be planned without the deferred skill.
        Assert.Single(questions, item => item.Outcome is not null);
        Assert.DoesNotContain(questions, item => item.Outcome is null);
        Assert.Equal(before, await ReadMasterySnapshotAsync(email));
        Assert.Equal(
            1,
            await db.UserWordIntroductions.CountAsync(item => item.User.Email == email)
        );
    }

    [Fact]
    public async Task LeavingTheDashboardAbandonsTheActiveSessionAndFreesTheAccount()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        var sessionId = session.GetProperty("sessionId").GetGuid();

        var leave = await DeleteAsync(client, $"/api/study-sessions/{sessionId}");
        var restarted = await PostAsync(client, "/api/study-sessions", new { mode = "Topic" });

        Assert.Equal(HttpStatusCode.NoContent, leave.StatusCode);
        Assert.Equal(HttpStatusCode.Created, restarted.StatusCode);
        var restartedSession = await ReadJsonAsync(restarted);
        Assert.NotEqual(sessionId, restartedSession.GetProperty("sessionId").GetGuid());

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.Equal(
            StudySessionStatus.Abandoned,
            await db
                .StudySessions.Where(item => item.Id == sessionId)
                .Select(item => item.Status)
                .SingleAsync()
        );
    }

    [Fact]
    public async Task DeferringTheLastRemainingSkillIsRejected()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        var sessionId = session.GetProperty("sessionId").GetGuid();

        var first = await PostAsync(
            client,
            $"/api/study-sessions/{sessionId}/deferrals",
            new { dimension = "WrittenRecall" }
        );
        var second = await PostAsync(
            client,
            $"/api/study-sessions/{sessionId}/deferrals",
            new { dimension = "WrittenRecognition" }
        );

        Assert.Equal(HttpStatusCode.OK, first.StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, second.StatusCode);
    }

    [Fact]
    public async Task DeferralAppliesWhenTheNextSessionIsCreated()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/deferrals",
            new { dimension = "WrittenRecall" }
        );

        var next = await StartTopicAsync(
            client,
            GetTopicId(await client.GetFromJsonAsync<JsonElement>("/api/study"), "JobsAndWork")
        );

        Assert.Equal(
            "WrittenRecognition",
            next.GetProperty("question").GetProperty("dimension").GetString()
        );
    }

    [Fact]
    public async Task ContinueKeepsAnActiveSessionThenReturnsToTheFirstIncompleteTopic()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var session = await StartTopicAsync(client);

        while (
            session.GetProperty("question").GetProperty("dimension").GetString()
            == "WrittenRecognition"
        )
            session = await AnswerUnknownAndReadSessionAsync(client, session);

        var deferredResponse = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/deferrals",
            new { dimension = "WrittenRecall" }
        );
        var deferred = await ReadJsonAsync(deferredResponse);
        Assert.Equal(HttpStatusCode.OK, deferredResponse.StatusCode);
        Assert.Equal("Completed", deferred.GetProperty("status").GetString());

        var duringPause = await client.GetFromJsonAsync<JsonElement>("/api/study");
        Assert.Equal(
            "TechnologyAndMedia",
            duringPause.GetProperty("curriculumTopic").GetProperty("topic").GetString()
        );
        Assert.Equal(
            "JobsAndWork",
            duringPause
                .GetProperty("nextAction")
                .GetProperty("topic")
                .GetProperty("topic")
                .GetString()
        );

        var nextTopic = await StartTopicAsync(client);
        Assert.Equal(
            "JobsAndWork",
            nextTopic.GetProperty("topic").GetProperty("topic").GetString()
        );
        Assert.Equal(
            "WrittenRecognition",
            nextTopic.GetProperty("question").GetProperty("dimension").GetString()
        );

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        await db.UserStudySkillPauses.Where(item => item.User.Email == email).ExecuteDeleteAsync();

        var stillActive = await StartTopicAsync(client);
        Assert.Equal(
            nextTopic.GetProperty("sessionId").GetGuid(),
            stillActive.GetProperty("sessionId").GetGuid()
        );

        while (nextTopic.GetProperty("status").GetString() == "Active")
            nextTopic = await AnswerUnknownAndReadSessionAsync(client, nextTopic);

        var afterPause = await StartTopicAsync(client);
        Assert.Equal(
            "TechnologyAndMedia",
            afterPause.GetProperty("topic").GetProperty("topic").GetString()
        );
        Assert.Equal(
            "WrittenRecall",
            afterPause.GetProperty("question").GetProperty("dimension").GetString()
        );
    }

    [Fact]
    public async Task DoubleSubmitReturnsConflictAndOnlyAdvancesOnce()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        var question = session.GetProperty("question");
        var payload = new
        {
            position = question.GetProperty("position").GetInt32(),
            wordId = question.GetProperty("wordId").GetInt32(),
            selectedIndex = (int?)null,
            writtenAnswer = (string?)null,
        };

        var first = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers",
            payload
        );
        var second = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers",
            payload
        );

        Assert.Equal(HttpStatusCode.OK, first.StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, second.StatusCode);
        var current = await client.GetFromJsonAsync<JsonElement>(
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}"
        );
        Assert.Equal(1, current.GetProperty("progress").GetProperty("answeredCount").GetInt32());
    }

    [Fact]
    public async Task InvalidAnswerDoesNotCreateMasteryOrCurriculumProgress()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var session = await StartTopicAsync(client);
        var question = session.GetProperty("question");

        var response = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers",
            new
            {
                position = question.GetProperty("position").GetInt32(),
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex = 99,
            }
        );

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.False(await db.UserWordMastery.AnyAsync(item => item.User.Email == email));
        Assert.False(await db.UserWordIntroductions.AnyAsync(item => item.User.Email == email));
    }

    [Fact]
    public async Task LegacyTopicSwitchRequiresConfirmationAndPreservesTheActiveSession()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study");
        var first = await StartTopicAsync(client);
        await AnswerUnknownAsync(client, first);

        var topicId = GetTopicId(overview, "Colors");
        var withoutConfirmation = await PostAsync(
            client,
            "/api/study-sessions",
            new { mode = "Topic", curriculumTopicId = topicId }
        );
        Assert.Equal(HttpStatusCode.Conflict, withoutConfirmation.StatusCode);

        var replacementResponse = await PostAsync(
            client,
            "/api/study-sessions",
            new
            {
                mode = "Topic",
                curriculumTopicId = topicId,
                replaceActiveSession = true,
            }
        );
        replacementResponse.EnsureSuccessStatusCode();
        var replacement = await ReadJsonAsync(replacementResponse);
        var oldResponse = await client.GetAsync(
            $"/api/study-sessions/{first.GetProperty("sessionId").GetGuid()}"
        );

        Assert.NotEqual(
            first.GetProperty("sessionId").GetGuid(),
            replacement.GetProperty("sessionId").GetGuid()
        );
        Assert.Equal(HttpStatusCode.Conflict, oldResponse.StatusCode);
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.Equal(1, await db.UserWordMastery.CountAsync(item => item.User.Email == email));
        Assert.Equal(
            1,
            await db.UserWordIntroductions.CountAsync(item => item.User.Email == email)
        );
    }

    [Fact]
    public async Task OpeningAnUnansweredTopicDoesNotReplaceTheLastPracticedTopic()
    {
        using var client = CreateClient();
        await RegisterAsync(client);
        const string options = "?questionPackage=1&endOfSessionRetry=1&separateReview=1&answeredHome=1";
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        var firstTopicId = overview.GetProperty("curriculumTopic").GetProperty("id").GetInt32();
        var colorId = GetTopicId(overview, "Colors");
        var endpoint = "/api/study-sessions" + options;

        var empty = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = colorId }));
        var initialHome = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.Equal(firstTopicId, initialHome.GetProperty("homeTopic").GetProperty("id").GetInt32());
        Assert.False(initialHome.GetProperty("nextAction").GetProperty("hasAnswers").GetBoolean());

        var first = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions/continue" + options, new { }));
        Assert.Equal(firstTopicId, first.GetProperty("topic").GetProperty("id").GetInt32());
        first = await AnswerPackagedAsync(client, first, reveal: true);
        var attempted = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.True(attempted.GetProperty("nextAction").GetProperty("hasAnswers").GetBoolean());

        var other = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = colorId }));
        Assert.NotEqual(empty.GetProperty("sessionId").GetGuid(), other.GetProperty("sessionId").GetGuid());
        var home = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.Equal(firstTopicId, home.GetProperty("homeTopic").GetProperty("id").GetInt32());
        Assert.False(home.GetProperty("nextAction").GetProperty("hasAnswers").GetBoolean());
        Assert.Contains(home.GetProperty("suspendedTopicIds").EnumerateArray(), item => item.GetInt32() == firstTopicId);

        var restored = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions/continue" + options, new { }));
        Assert.Equal(first.GetProperty("sessionId").GetGuid(), restored.GetProperty("sessionId").GetGuid());
        Assert.Equal(first.GetProperty("questionPackage").GetRawText(), restored.GetProperty("questionPackage").GetRawText());
        var finalHome = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.DoesNotContain(finalHome.GetProperty("suspendedTopicIds").EnumerateArray(), item => item.GetInt32() == colorId);
    }

    [Fact]
    public async Task TopicAndReviewSwitchesPreserveQuestionOrderAndProgress()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        const string options = "?questionPackage=1&endOfSessionRetry=1&separateReview=1";
        var endpoint = "/api/study-sessions" + options;
        var seed = await StartTopicAsync(client);
        while (seed.GetProperty("status").GetString() == "Active")
            seed = await AnswerUnknownAndReadSessionAsync(client, seed);
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        var animalId = GetTopicId(overview, "JobsAndWork");
        var colorId = GetTopicId(overview, "Colors");
        var first = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = animalId }));
        first = await AnswerPackagedAsync(client, first, reveal: true);
        var firstId = first.GetProperty("sessionId").GetGuid();
        var second = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = colorId }));
        second = await AnswerPackagedAsync(client, second);
        var secondId = second.GetProperty("sessionId").GetGuid();
        var switched = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.Equal(colorId, switched.GetProperty("homeTopic").GetProperty("id").GetInt32());
        Assert.Contains(switched.GetProperty("suspendedTopicIds").EnumerateArray(), item => item.GetInt32() == animalId);

        var restored = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = animalId }));
        Assert.Equal(firstId, restored.GetProperty("sessionId").GetGuid());
        Assert.Equal(first.GetProperty("progress").GetRawText(), restored.GetProperty("progress").GetRawText());
        Assert.Equal(first.GetProperty("questionPackage").GetRawText(), restored.GetProperty("questionPackage").GetRawText());
        Assert.NotEqual(first.GetProperty("revision").GetString(), restored.GetProperty("revision").GetString());
        var staleQuestion = first.GetProperty("questionPackage")[0].GetProperty("question");
        var stale = await PostAsync(client, $"/api/study-sessions/{firstId}/answers" + options, new
        {
            position = staleQuestion.GetProperty("position").GetInt32(),
            wordId = staleQuestion.GetProperty("wordId").GetInt32(),
            expectedRevision = first.GetProperty("revision").GetString()
        });
        Assert.Equal(HttpStatusCode.Conflict, stale.StatusCode);

        await MakeMasteryDueAsync(email);
        var review = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Review" }));
        Assert.Equal("Review", review.GetProperty("mode").GetString());
        review = await AnswerPackagedAsync(client, review, reveal: true);
        var resumedSecond = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Topic", curriculumTopicId = colorId }));
        Assert.Equal(secondId, resumedSecond.GetProperty("sessionId").GetGuid());
        Assert.Equal(second.GetProperty("questionPackage").GetRawText(), resumedSecond.GetProperty("questionPackage").GetRawText());
        var reviewReturn = await client.GetFromJsonAsync<JsonElement>("/api/study" + options);
        Assert.True(reviewReturn.GetProperty("hasSuspendedReview").GetBoolean());
        var resumedReview = await ReadJsonAsync(await PostAsync(client, endpoint, new { mode = "Review" }));
        Assert.Equal(review.GetProperty("sessionId").GetGuid(), resumedReview.GetProperty("sessionId").GetGuid());
        Assert.Equal(review.GetProperty("questionPackage").GetRawText(), resumedReview.GetProperty("questionPackage").GetRawText());

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.Equal(1, await db.StudySessions.CountAsync(item => item.User.Email == email && item.Status == StudySessionStatus.Active));
        Assert.Equal(2, await db.StudySessions.CountAsync(item => item.User.Email == email && item.Status == StudySessionStatus.Suspended));
    }

    [Fact]
    public async Task SessionIsHiddenFromAnotherUser()
    {
        using var owner = CreateClient();
        using var other = CreateClient();
        await RegisterAsync(owner);
        await RegisterAsync(other);
        var session = await StartTopicAsync(owner);

        var response = await other.GetAsync(
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}"
        );

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    [Fact]
    public async Task MutationWithoutXsrfReturnsBadRequest()
    {
        using var client = CreateClient();
        await RegisterAsync(client);

        var response = await client.PostAsJsonAsync("/api/study-sessions", new { mode = "Topic" });

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
    }

    // Every field a deferral must leave untouched, flattened so a mismatch
    // names the column that moved.
    private async Task<List<string>> ReadMasterySnapshotAsync(string email)
    {
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var masteries = await db
            .UserWordMastery.AsNoTracking()
            .Where(item => item.User.Email == email)
            .OrderBy(item => item.WordId)
            .ThenBy(item => item.Dimension)
            .ToListAsync();
        return masteries
            .Select(item =>
                $"{item.WordId}|{item.Dimension}|stage={item.Stage}|correct={item.CorrectCount}"
                + $"|review={item.ReviewCount}|wrong={item.WrongCount}"
                + $"|next={item.NextReviewAtUtc:O}|last={item.LastStudiedAtUtc:O}"
            )
            .ToList();
    }

    private async Task MakeMasteryDueAsync(string email)
    {
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var dueAt = DateTimeOffset.UtcNow.AddMinutes(-1);
        await db
            .UserWordMastery.Where(item => item.User.Email == email)
            .ExecuteUpdateAsync(setters =>
                setters.SetProperty(item => item.NextReviewAtUtc, dueAt)
            );
    }

    [Fact]
    public async Task StartingASessionFromAnotherDevice_DoesNotJoinTheWinner()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var userId = await ReadUserIdAsync(email);

        // The session is owned by the browser that starts it, even though the
        // account itself may stay signed in on several devices.
        await using var scope = factory.Services.CreateAsyncScope();
        var service = scope.ServiceProvider.GetRequiredService<StudyService>();
        _ = await service.StartOrResumeAsync(
            userId,
            new StartStudySessionRequest(StudySessionMode.Topic),
            CancellationToken.None
        );

        using var response = await PostAsync(phone, "/api/study-sessions", new { mode = "Topic" });

        // A second device must neither join the winning question sequence nor
        // silently create another active session.
        Assert.Equal(HttpStatusCode.Conflict, response.StatusCode);

        await using var verifyScope = factory.Services.CreateAsyncScope();
        var verifyDb = verifyScope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        Assert.Equal(
            1,
            await verifyDb.StudySessions.CountAsync(item =>
                item.UserId == userId && item.Status == StudySessionStatus.Active
            )
        );
    }

    [Fact]
    public async Task StartingASessionFromAnotherDevice_ReportsAMachineReadableCode()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var userId = await ReadUserIdAsync(email);

        await using var scope = factory.Services.CreateAsyncScope();
        var service = scope.ServiceProvider.GetRequiredService<StudyService>();
        _ = await service.StartOrResumeAsync(
            userId,
            new StartStudySessionRequest(StudySessionMode.Topic),
            CancellationToken.None
        );

        using var response = await PostAsync(phone, "/api/study-sessions", new { mode = "Topic" });

        Assert.Equal(HttpStatusCode.Conflict, response.StatusCode);
        var body = await ReadJsonAsync(response);
        // A stable code lets the client recognize this specific conflict without
        // pattern-matching the human-facing message.
        Assert.Equal("study_session_owned_by_another_device", body.GetProperty("code").GetString());
    }

    [Fact]
    public async Task AnotherDeviceCanExplicitlyTakeOverAnActiveSession()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var session = await StartTopicAsync(phone);
        using var otherDevice = CreateClient();
        await LoginAsync(otherDevice, email);

        var takeover = await PostAsync(otherDevice, "/api/study-sessions/takeover", new { });
        Assert.Equal(HttpStatusCode.OK, takeover.StatusCode);
        var takenOver = await ReadJsonAsync(takeover);
        Assert.Equal(
            session.GetProperty("sessionId").GetGuid(),
            takenOver.GetProperty("sessionId").GetGuid()
        );

        var oldOwner = await phone.GetAsync(
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}"
        );
        Assert.Equal(HttpStatusCode.NotFound, oldOwner.StatusCode);
    }

    [Fact]
    public async Task QuestionPackageIsOptInAndOnlyTheOwningDeviceCanReadIt()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var start = await PostAsync(
            phone,
            "/api/study-sessions/continue?questionPackage=1",
            new { }
        );
        var session = await ReadJsonAsync(start);
        Assert.True(start.Headers.CacheControl?.NoStore);
        var package = session.GetProperty("questionPackage");
        Assert.Equal(
            session.GetProperty("progress").GetProperty("totalCount").GetInt32(),
            package.GetArrayLength()
        );
        Assert.False(string.IsNullOrWhiteSpace(session.GetProperty("revision").GetString()));
        Assert.True(package[0].TryGetProperty("correctAnswer", out _));
        Assert.Contains(
            package.EnumerateArray(),
            item => item.GetProperty("acceptedAnswers").ValueKind == JsonValueKind.Array
        );

        var url = $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}";
        var legacy = await phone.GetFromJsonAsync<JsonElement>(url);
        Assert.False(legacy.TryGetProperty("questionPackage", out _));
        Assert.False(legacy.TryGetProperty("revision", out _));
        using var web = CreateClient();
        await LoginAsync(web, email);
        using var denied = await web.GetAsync(url + "?questionPackage=1");
        Assert.Equal(HttpStatusCode.Conflict, denied.StatusCode);
        Assert.DoesNotContain("questionPackage", await denied.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task RevisionedAnswerAcknowledgesAnIdenticalRetryWithoutApplyingItAgain()
    {
        using var phone = CreateClient();
        await RegisterAsync(phone);
        var started = await PostAsync(
            phone,
            "/api/study-sessions/continue?questionPackage=1",
            new { }
        );
        var session = await ReadJsonAsync(started);
        var url = $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers";
        var question = session.GetProperty("question");
        var answer = new
        {
            position = question.GetProperty("position").GetInt32(),
            wordId = question.GetProperty("wordId").GetInt32(),
            selectedIndex = 0,
            expectedRevision = session.GetProperty("revision").GetString(),
        };
        using var saved = await PostAsync(phone, url, answer);
        using var replayed = await PostAsync(phone, url, answer);
        using var changed = await PostAsync(phone, url, answer with { selectedIndex = 1 });

        Assert.Equal(HttpStatusCode.OK, saved.StatusCode);
        Assert.Equal(HttpStatusCode.OK, replayed.StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, changed.StatusCode);
        var savedSession = (await ReadJsonAsync(saved)).GetProperty("session");
        var replayedSession = (await ReadJsonAsync(replayed)).GetProperty("session");
        Assert.Equal(
            savedSession.GetProperty("revision").GetString(),
            replayedSession.GetProperty("revision").GetString()
        );
        Assert.Equal(
            1,
            replayedSession.GetProperty("progress").GetProperty("answeredCount").GetInt32()
        );
        Assert.False(replayedSession.TryGetProperty("questionPackage", out _));
    }

    [Fact]
    public async Task ReportsPreserveQuestionSnapshotsAndAreIdempotentAcrossDevices()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var userId = await ReadUserIdAsync(email);
        using var outsider = CreateClient();
        await RegisterAsync(outsider);
        const string options = "?questionPackage=1&endOfSessionRetry=1";
        var session = await ReadJsonAsync(await PostAsync(phone, "/api/study-sessions/continue" + options, new { }));
        var sessionId = session.GetProperty("sessionId").GetGuid();
        var url = $"/api/study-sessions/{sessionId}";
        var firstRoundCount = session.GetProperty("firstRoundQuestionCount").GetInt32();
        var first = session.GetProperty("question");
        var before = new ReportStudyQuestionRequest(
            first.GetProperty("position").GetInt32(),
            first.GetProperty("wordId").GetInt32(),
            DateTimeOffset.UtcNow
        );
        using var denied = await PostAsync(outsider, url + "/reports", before);
        Assert.Equal(HttpStatusCode.NotFound, denied.StatusCode);
        using var noToken = await phone.PostAsJsonAsync(url + "/reports", before);
        Assert.Equal(HttpStatusCode.BadRequest, noToken.StatusCode);
        using var saved = await PostAsync(phone, url + "/reports", before);
        Assert.Equal(HttpStatusCode.NoContent, saved.StatusCode);

        for (var position = 0; position < firstRoundCount; position++)
        {
            var packaged = session.GetProperty("questionPackage")[0];
            var question = packaged.GetProperty("question");
            var wordId = question.GetProperty("wordId").GetInt32();
            var correct = packaged.GetProperty("correctIndex");
            var selectedIndex = correct.ValueKind == JsonValueKind.Number
                ? (correct.GetInt32() + 1) % question.GetProperty("options").GetArrayLength()
                : (int?)null;
            var rawAnswer = selectedIndex is null ? "  my wrong answer  " : null;
            using var response = await PostAsync(phone, url + "/answers" + options, new
            {
                position, wordId, selectedIndex, writtenAnswer = rawAnswer,
                expectedRevision = session.GetProperty("revision").GetString(),
            });
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            var receipt = await ReadJsonAsync(response);
            Assert.Equal("Wrong", receipt.GetProperty("outcome").GetString());
            session = receipt.GetProperty("session");
            var report = new ReportStudyQuestionRequest(position, wordId, DateTimeOffset.UtcNow,
                WrittenAnswer: rawAnswer, SelectedIndex: selectedIndex, Outcome: StudyOutcome.Wrong);
            using var reported = await PostAsync(phone, url + "/reports", report);
            Assert.Equal(HttpStatusCode.NoContent, reported.StatusCode);
        }
        var retry = session.GetProperty("question");
        var retryReport = new ReportStudyQuestionRequest(
            retry.GetProperty("position").GetInt32(), retry.GetProperty("wordId").GetInt32(),
            DateTimeOffset.UtcNow
        );
        Assert.Equal(firstRoundCount, retryReport.Position);
        using var otherDevice = CreateClient();
        await LoginAsync(otherDevice, email);
        using var repeated = await PostAsync(otherDevice, url + "/reports", before with { Draft = "changed" });
        Assert.Equal(HttpStatusCode.NoContent, repeated.StatusCode);
        using var retrySaved = await PostAsync(phone, url + "/reports", retryReport);
        Assert.Equal(HttpStatusCode.NoContent, retrySaved.StatusCode);

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var reports = await db.StudyQuestionReports.Where(item => item.UserId == userId)
            .OrderBy(item => item.Position).ToListAsync();
        Assert.Equal(firstRoundCount + 1, reports.Count);
        Assert.All(reports, item => Assert.False(string.IsNullOrWhiteSpace(item.ImportKey)));
        using var firstSnapshot = JsonDocument.Parse(reports[0].Snapshot);
        Assert.Equal(first.GetProperty("prompt").GetString(), firstSnapshot.RootElement.GetProperty("promptSnapshot").GetString());
        Assert.Equal(JsonValueKind.Null, firstSnapshot.RootElement.GetProperty("reportedAnswer").GetProperty("outcome").ValueKind);
        using var written = JsonDocument.Parse(reports.First(item =>
            item.Snapshot.Contains("my wrong answer")).Snapshot);
        Assert.Equal("  my wrong answer  ", written.RootElement.GetProperty("reportedAnswer").GetProperty("writtenAnswer").GetString());
        Assert.Equal(JsonValueKind.Array, written.RootElement.GetProperty("acceptedAnswersSnapshot").ValueKind);
        using var retrySnapshot = JsonDocument.Parse(reports[^1].Snapshot);
        Assert.True(retrySnapshot.RootElement.GetProperty("isRetry").GetBoolean());

        var username = await db.Users.Where(item => item.Id == userId).Select(item => item.UserName!).SingleAsync();
        using var exported = new StringWriter();
        await StudyReportCommand.RunAsync(db, ["reports", "export", username], exported);
        using var export = JsonDocument.Parse(exported.ToString());
        Assert.Equal(reports.Count, export.RootElement.GetArrayLength());
        Assert.Equal(reports[0].ImportKey, export.RootElement[0].GetProperty("importKey").GetString());
        using var reviewed = new StringWriter();
        await StudyReportCommand.RunAsync(db, ["reports", "review", username, reports[0].Id.ToString()], reviewed);
        using var pending = new StringWriter();
        await StudyReportCommand.RunAsync(db, ["reports", "export", username], pending);
        using var pendingExport = JsonDocument.Parse(pending.ToString());
        Assert.Equal(reports.Count - 1, pendingExport.RootElement.GetArrayLength());
    }

    [Fact]
    public async Task NewWordRequiresBothCorrectDirectionsAndRepairKeepsTheInitialFailure()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        const string options = "?questionPackage=1&endOfSessionRetry=1";
        var session = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions/continue" + options, new { }));
        var first = session.GetProperty("question");
        var firstWordId = first.GetProperty("wordId").GetInt32();
        var total = session.GetProperty("firstRoundQuestionCount").GetInt32();

        session = await AnswerPackagedAsync(client, session, reveal: true);
        Assert.Equal(0, session.GetProperty("topic").GetProperty("recognitionWordCount").GetInt32());
        await using (var scope = factory.Services.CreateAsyncScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
            Assert.False(await db.UserWordMastery.AnyAsync(item => item.User.Email == email));
            Assert.True(await db.UserWordIntroductions.AnyAsync(item => item.User.Email == email));
        }

        for (var position = 1; position < total; position++)
            session = await AnswerPackagedAsync(client, session);
        Assert.Equal("Active", session.GetProperty("status").GetString());
        Assert.Equal(3, session.GetProperty("topic").GetProperty("introducedWordCount").GetInt32());
        Assert.Equal(firstWordId, session.GetProperty("question").GetProperty("wordId").GetInt32());
        session = await AnswerPackagedAsync(client, session);
        Assert.Equal("Completed", session.GetProperty("status").GetString());
        Assert.Equal(4, session.GetProperty("topic").GetProperty("introducedWordCount").GetInt32());
        await using var finalScope = factory.Services.CreateAsyncScope();
        var finalDb = finalScope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var repaired = await finalDb.UserWordMastery.SingleAsync(item =>
            item.User.Email == email && item.WordId == firstWordId
            && item.Dimension == VocabularyMasteryDimension.WrittenRecognition);
        Assert.Equal(StudyOutcome.Review, repaired.LastOutcome);
        Assert.Equal(0, repaired.Stage);
        Assert.Equal(1, repaired.ReviewCount);
        Assert.InRange(repaired.NextReviewAtUtc, DateTimeOffset.UtcNow.AddMinutes(8), DateTimeOffset.UtcNow.AddMinutes(11));
    }

    [Fact]
    public async Task MixedContinuationKeepsLegacyProgressAndAppendsFiveDueReviews()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var source = await StartTopicAsync(client);
        while (source.GetProperty("status").GetString() == "Active")
            source = await AnswerUnknownAndReadSessionAsync(client, source);
        Assert.True(source.GetProperty("topic").GetProperty("isCompleted").GetBoolean());
        await MakeMasteryDueAsync(email);

        const string options = "?questionPackage=1&endOfSessionRetry=1";
        var url = $"/api/study-sessions/{source.GetProperty("sessionId").GetGuid()}/continue" + options;
        var session = await ReadJsonAsync(await PostAsync(client, url, new { }));
        Assert.Equal("Topic", session.GetProperty("mode").GetString());
        var questions = session.GetProperty("questionPackage").EnumerateArray()
            .Select(item => item.GetProperty("question")).ToList();
        var introductions = questions.Where(item => item.GetProperty("isIntroduction").GetBoolean()).ToList();
        var reviews = questions.Where(item => !item.GetProperty("isIntroduction").GetBoolean()).ToList();
        Assert.NotEmpty(introductions);
        Assert.InRange(introductions.Select(item => item.GetProperty("wordId").GetInt32()).Distinct().Count(), 1, 5);
        Assert.InRange(questions.Count, 1, 15);
        Assert.Equal(5, reviews.Count);
        Assert.Equal(introductions.Concat(reviews).Select(item => item.GetProperty("position").GetInt32()),
            questions.Select(item => item.GetProperty("position").GetInt32()));
        Assert.Empty(introductions.Select(item => item.GetProperty("wordId").GetInt32())
            .Intersect(reviews.Select(item => item.GetProperty("wordId").GetInt32())));
        var overview = await client.GetFromJsonAsync<JsonElement>("/api/study?endOfSessionRetry=1");
        Assert.True(GetTopics(overview).First().GetProperty("isCompleted").GetBoolean());
    }

    [Fact]
    public async Task QueuedReviewLimitsBatchesAndSchedulesAnswersWithoutImmediateRetries()
    {
        using var client = CreateClient();
        var userId = await ReadUserIdAsync(await RegisterAsync(client));
        const string options = "?questionPackage=1&endOfSessionRetry=1&separateReview=1&reviewQueue=1";

        using var empty = await PostAsync(client, "/api/study-sessions" + options + $"&reviewBatchId={Guid.NewGuid()}", new { mode = "Review" });
        Assert.Equal(HttpStatusCode.Conflict, empty.StatusCode);

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        var words = await db.Words.OrderBy(word => word.Id).Take(12).ToListAsync();
        if (words.Count == 11)
        {
            var extra = new Word
            {
                English = "GEYSER", TurkishTranslations = ["GAYZER"], PartOfSpeech = WordPartOfSpeech.Noun,
                Level = WordLevel.A1, Topic = WordTopic.NatureAndWeather,
            };
            db.Words.Add(extra);
            await db.SaveChangesAsync();
            words.Add(extra);
        }
        var now = DateTimeOffset.UtcNow;
        var queued = words.SelectMany(word => StudyPlanner.SupportedDimensions.Select(dimension =>
            new UserWordMastery
            {
                UserId = userId, WordId = word.Id, Dimension = dimension,
                LastStudiedAtUtc = now.AddDays(-2), LastOutcome = StudyOutcome.Correct,
            })).ToArray();
        Assert.Equal(24, queued.Length);
        for (var index = 0; index < queued.Length; index++)
            queued[index].NextReviewAtUtc = index == 23 ? now.AddDays(1) : now.AddMinutes(-60 + index);
        db.UserWordMastery.AddRange(queued);
        await db.SaveChangesAsync();

        var firstId = Guid.NewGuid();
        var firstUrl = "/api/study-sessions" + options + $"&reviewBatchId={firstId}";
        using var started = await PostAsync(client, firstUrl, new { mode = "Review" });
        Assert.Equal(HttpStatusCode.Created, started.StatusCode);
        var batch = await ReadJsonAsync(started);
        Assert.Equal(firstId, batch.GetProperty("sessionId").GetGuid());
        Assert.Equal(10, batch.GetProperty("questionPackage").GetArrayLength());
        using var replay = await PostAsync(client, firstUrl, new { mode = "Review" });
        Assert.Equal(HttpStatusCode.OK, replay.StatusCode);
        Assert.Equal(firstId, (await ReadJsonAsync(replay)).GetProperty("sessionId").GetGuid());

        var question = batch.GetProperty("questionPackage")[0].GetProperty("question");
        var selectedIndex = batch.GetProperty("questionPackage")[0].GetProperty("correctIndex").GetInt32();
        using var wrong = await PostAsync(client, $"/api/study-sessions/{firstId}/answers" + options, new
        {
            position = question.GetProperty("position").GetInt32(),
            wordId = question.GetProperty("wordId").GetInt32(),
            selectedIndex = (selectedIndex + 1) % question.GetProperty("options").GetArrayLength(),
            expectedRevision = batch.GetProperty("revision").GetString(),
        });
        Assert.Equal(HttpStatusCode.OK, wrong.StatusCode);
        var answer = await ReadJsonAsync(wrong);
        Assert.Equal("Wrong", answer.GetProperty("outcome").GetString());
        Assert.Equal(9, answer.GetProperty("session").GetProperty("questionPackage").GetArrayLength());
        Assert.Equal(10, answer.GetProperty("session").GetProperty("progress").GetProperty("totalCount").GetInt32());
        db.ChangeTracker.Clear();
        var retry = await db.UserWordMastery.AsNoTracking().SingleAsync(item =>
            item.UserId == userId && item.WordId == queued[0].WordId && item.Dimension == queued[0].Dimension);
        Assert.Equal(TimeSpan.FromMinutes(10), retry.NextReviewAtUtc - retry.LastStudiedAtUtc);

        var secondId = Guid.NewGuid();
        var second = await ReadJsonAsync(await PostAsync(client,
            "/api/study-sessions" + options + $"&reviewBatchId={secondId}", new { mode = "Review" }));
        Assert.Equal(secondId, second.GetProperty("sessionId").GetGuid());
        Assert.Equal(queued.Skip(1).Take(10).Select(item => (item.WordId, item.Dimension.ToString())), Keys(second));
        Assert.Equal(StudySessionStatus.Abandoned, await db.StudySessions.AsNoTracking()
            .Where(item => item.Id == firstId).Select(item => item.Status).SingleAsync());

        await db.UserWordMastery.Where(item => item.UserId == userId)
            .ExecuteUpdateAsync(setters => setters.SetProperty(item => item.NextReviewAtUtc, now.AddDays(1)));
        foreach (var item in queued.Skip(1).Take(3))
            await db.UserWordMastery.Where(row => row.UserId == userId && row.WordId == item.WordId && row.Dimension == item.Dimension)
                .ExecuteUpdateAsync(setters => setters.SetProperty(row => row.NextReviewAtUtc, item.NextReviewAtUtc));
        await db.UserWordMastery.Where(item => item.UserId == userId && item.WordId == retry.WordId && item.Dimension == retry.Dimension)
            .ExecuteUpdateAsync(setters => setters.SetProperty(item => item.NextReviewAtUtc, now.AddSeconds(-1)));

        var third = await ReadJsonAsync(await PostAsync(client,
            "/api/study-sessions" + options + $"&reviewBatchId={Guid.NewGuid()}", new { mode = "Review" }));
        Assert.Equal(queued.Skip(1).Take(3).Append(queued[0]).Select(item => (item.WordId, item.Dimension.ToString())), Keys(third));

        static IEnumerable<(int, string)> Keys(JsonElement session) =>
            session.GetProperty("questionPackage").EnumerateArray().Select(item => item.GetProperty("question"))
                .Select(item => (item.GetProperty("wordId").GetInt32(), item.GetProperty("dimension").GetString()!));
    }

    [Fact]
    public async Task SeparateReviewContinuationKeepsNewWordsAndReviewInDistinctSessions()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        var source = await StartTopicAsync(client);
        while (source.GetProperty("status").GetString() == "Active")
            source = await AnswerUnknownAndReadSessionAsync(client, source);
        await MakeMasteryDueAsync(email);

        const string options = "?questionPackage=1&endOfSessionRetry=1&separateReview=1";
        var url = $"/api/study-sessions/{source.GetProperty("sessionId").GetGuid()}/continue" + options;
        var topic = await ReadJsonAsync(await PostAsync(client, url + "&nextMode=Topic", new { }));
        Assert.Equal("Topic", topic.GetProperty("mode").GetString());
        Assert.All(topic.GetProperty("questionPackage").EnumerateArray(),
            item => Assert.True(item.GetProperty("question").GetProperty("isIntroduction").GetBoolean()));
        while (topic.GetProperty("status").GetString() == "Active")
            topic = await AnswerPackagedAsync(client, topic);

        var summary = topic.GetProperty("summary");
        Assert.True(summary.GetProperty("reviewQuestionCount").GetInt32() > 0);
        Assert.True(summary.GetProperty("canContinueTopic").GetBoolean());
        var review = await ReadJsonAsync(await PostAsync(client,
            $"/api/study-sessions/{topic.GetProperty("sessionId").GetGuid()}/continue" + options + "&nextMode=Review",
            new { }));
        Assert.Equal("Review", review.GetProperty("mode").GetString());
        Assert.All(review.GetProperty("questionPackage").EnumerateArray(),
            item => Assert.False(item.GetProperty("question").GetProperty("isIntroduction").GetBoolean()));
        var firstRound = review.GetProperty("firstRoundQuestionCount").GetInt32();
        review = await AnswerPackagedAsync(client, review, reveal: true);
        Assert.Equal(firstRound + 1, review.GetProperty("progress").GetProperty("totalCount").GetInt32());
        while (review.GetProperty("status").GetString() == "Active")
            review = await AnswerPackagedAsync(client, review);
        Assert.True(review.GetProperty("summary").GetProperty("canContinueTopic").GetBoolean());
    }

    [Fact]
    public async Task UnifiedContinueFallsBackToDueReviewsAndResumesThem()
    {
        using var client = CreateClient();
        var email = await RegisterAsync(client);
        for (var index = 0; index < WordMatchApiFactory.TopicOrder.Length; index++)
        {
            var source = await StartTopicAsync(client);
            while (source.GetProperty("status").GetString() == "Active")
                source = await AnswerUnknownAndReadSessionAsync(client, source);
        }

        await MakeMasteryDueAsync(email);
        const string options = "?questionPackage=1&endOfSessionRetry=1";
        var session = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions/continue" + options, new { }));
        Assert.Equal("Review", session.GetProperty("mode").GetString());
        Assert.InRange(session.GetProperty("firstRoundQuestionCount").GetInt32(), 1, 10);
        var resumed = await ReadJsonAsync(await PostAsync(client, "/api/study-sessions/continue" + options, new { }));
        Assert.Equal(session.GetProperty("sessionId").GetGuid(), resumed.GetProperty("sessionId").GetGuid());
    }

    private async Task<JsonElement> AnswerPackagedAsync(HttpClient client, JsonElement session, bool reveal = false)
    {
        var packaged = session.GetProperty("questionPackage")[0];
        var question = packaged.GetProperty("question");
        var correct = packaged.GetProperty("correctIndex");
        var selectedIndex = !reveal && correct.ValueKind == JsonValueKind.Number ? correct.GetInt32() : (int?)null;
        var writtenAnswer = !reveal && correct.ValueKind != JsonValueKind.Number
            ? packaged.GetProperty("acceptedAnswers")[0].GetString() : null;
        using var response = await PostAsync(client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers?questionPackage=1&endOfSessionRetry=1",
            new
            {
                position = question.GetProperty("position").GetInt32(),
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex,
                writtenAnswer,
                expectedRevision = session.GetProperty("revision").GetString()
            });
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return (await ReadJsonAsync(response)).GetProperty("session");
    }

    [Fact]
    public async Task FailedQuestionsRemainInAnOptedInSessionAcrossRetriesAndTakeover()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        const string options = "?questionPackage=1&endOfSessionRetry=1";
        using var start = await PostAsync(phone, "/api/study-sessions/continue" + options, new { });
        var session = await ReadJsonAsync(start);
        var firstRoundCount = session.GetProperty("firstRoundQuestionCount").GetInt32();
        Assert.True(firstRoundCount >= 2);
        var id = session.GetProperty("sessionId").GetGuid();
        var url = $"/api/study-sessions/{id}";
        var initialWordIds = new List<int>();

        for (var position = 0; position < firstRoundCount; position++)
        {
            var packaged = session.GetProperty("questionPackage")[0];
            var question = packaged.GetProperty("question");
            var wordId = question.GetProperty("wordId").GetInt32();
            Assert.Equal(position, question.GetProperty("position").GetInt32());
            if (position < 2)
                initialWordIds.Add(wordId);
            var correctIndex = packaged.GetProperty("correctIndex");
            var correctChoice = correctIndex.ValueKind == JsonValueKind.Number
                ? correctIndex.GetInt32()
                : (int?)null;
            var answer = new
            {
                position,
                wordId,
                selectedIndex = position == 1 ? null : position == 0 && correctChoice is int choice
                    ? (choice + 1) % question.GetProperty("options").GetArrayLength() : correctChoice,
                writtenAnswer = correctChoice is not null || position == 1 ? null : position == 0
                    ? "definitely an incorrect answer" : packaged.GetProperty("acceptedAnswers")[0].GetString(),
                expectedRevision = session.GetProperty("revision").GetString(),
            };
            using var response = await PostAsync(phone, url + "/answers" + options, answer);
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            var receipt = await ReadJsonAsync(response);
            Assert.Equal(position switch { 0 => "Wrong", 1 => "Review", _ => "Correct" },
                receipt.GetProperty("outcome").GetString());
            session = receipt.GetProperty("session");
            if (position == 0)
            {
                using var replay = await PostAsync(phone, url + "/answers" + options, answer);
                Assert.Equal(HttpStatusCode.OK, replay.StatusCode);
                Assert.Equal(session.GetRawText(), (await ReadJsonAsync(replay)).GetProperty("session").GetRawText());
            }
        }

        Assert.Equal("Active", session.GetProperty("status").GetString());
        var package = session.GetProperty("questionPackage");
        Assert.Equal(initialWordIds, package.EnumerateArray().Select(item =>
            item.GetProperty("question").GetProperty("wordId").GetInt32()));
        using var web = CreateClient();
        await LoginAsync(web, email);
        using var takeover = await PostAsync(web, "/api/study-sessions/takeover", new { });
        Assert.Equal(HttpStatusCode.OK, takeover.StatusCode);
        var webSession = await ReadJsonAsync(takeover);
        Assert.False(webSession.TryGetProperty("questionPackage", out _));
        Assert.Equal(firstRoundCount, webSession.GetProperty("question").GetProperty("position").GetInt32());
        using var denied = await phone.GetAsync(url + options);
        Assert.Equal(HttpStatusCode.Conflict, denied.StatusCode);

        var firstRetry = package[0].GetProperty("question");
        using var failedRetry = await PostAsync(web, url + "/answers", new
        {
            position = firstRoundCount,
            wordId = firstRetry.GetProperty("wordId").GetInt32(),
        });
        var remaining = (await ReadJsonAsync(failedRetry)).GetProperty("session");
        Assert.Equal("Active", remaining.GetProperty("status").GetString());
        Assert.Equal(firstRoundCount + 1, remaining.GetProperty("question").GetProperty("position").GetInt32());

        foreach (var packaged in new[] { package[1], package[0] })
        {
            var question = remaining.GetProperty("question");
            var correct = packaged.GetProperty("correctIndex");
            using var response = await PostAsync(web, url + "/answers", new
            {
                position = question.GetProperty("position").GetInt32(),
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex = correct.ValueKind == JsonValueKind.Number ? correct.GetInt32() : (int?)null,
                writtenAnswer = correct.ValueKind == JsonValueKind.Number ? null
                    : packaged.GetProperty("acceptedAnswers")[0].GetString(),
            });
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            remaining = (await ReadJsonAsync(response)).GetProperty("session");
        }
        Assert.Equal("Completed", remaining.GetProperty("status").GetString());
    }

    [Fact]
    public async Task AnswerAndTakeoverSerializeAndTheOldRevisionCannotWriteAfterTakingBack()
    {
        using var phone = CreateClient();
        var email = await RegisterAsync(phone);
        var session = await ReadJsonAsync(
            await PostAsync(phone, "/api/study-sessions/continue?questionPackage=1", new { })
        );
        using var web = CreateClient();
        await LoginAsync(web, email);
        var url = $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}";
        var question = session.GetProperty("question");
        var answer = new
        {
            position = question.GetProperty("position").GetInt32(),
            wordId = question.GetProperty("wordId").GetInt32(),
            expectedRevision = session.GetProperty("revision").GetString(),
        };
        var attempt = PostAsync(phone, url + "/answers", answer);
        var takeover = await PostAsync(web, "/api/study-sessions/takeover", new { });
        using var original = await attempt;
        Assert.Contains(original.StatusCode, new[] { HttpStatusCode.OK, HttpStatusCode.Conflict });
        if (takeover.StatusCode == HttpStatusCode.Conflict)
            takeover = await PostAsync(web, "/api/study-sessions/takeover", new { });
        Assert.Equal(HttpStatusCode.OK, takeover.StatusCode);

        using var stale = await PostAsync(phone, url + "/answers", answer);
        Assert.Equal(HttpStatusCode.Conflict, stale.StatusCode);
        Assert.Equal(
            "study_session_owned_by_another_device",
            (await ReadJsonAsync(stale)).GetProperty("code").GetString()
        );
        using var back = await PostAsync(
            phone,
            "/api/study-sessions/takeover?questionPackage=1",
            new { }
        );
        Assert.Equal(HttpStatusCode.OK, back.StatusCode);
        using var staleAgain = await PostAsync(phone, url + "/answers", answer);
        Assert.Equal(HttpStatusCode.Conflict, staleAgain.StatusCode);
        var current = await phone.GetFromJsonAsync<JsonElement>(url);
        Assert.Equal(
            original.IsSuccessStatusCode ? 1 : 0,
            current.GetProperty("progress").GetProperty("answeredCount").GetInt32()
        );
    }

    private async Task<string> ReadUserIdAsync(string email)
    {
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
        return await db
            .Users.Where(user => user.Email == email)
            .Select(user => user.Id)
            .SingleAsync();
    }

    private async Task<string> RegisterAsync(HttpClient client)
    {
        var suffix = Guid.NewGuid().ToString("N");
        var email = $"study-{suffix}@example.com";
        var response = await PostAsync(
            client,
            "/api/auth/register",
            new
            {
                email,
                username = $"study-{suffix[..12]}",
                password = "Password1",
            }
        );
        response.EnsureSuccessStatusCode();
        return email;
    }

    // Signs a second HttpClient — a genuinely different device, with its own
    // cookie jar — into an account RegisterAsync already created.
    private async Task LoginAsync(HttpClient client, string email)
    {
        var response = await PostAsync(
            client,
            "/api/auth/login",
            new { identifier = email, password = "Password1" }
        );
        response.EnsureSuccessStatusCode();
    }

    private static IEnumerable<JsonElement> GetTopics(JsonElement overview) =>
        overview
            .GetProperty("levels")
            .EnumerateArray()
            .SelectMany(level => level.GetProperty("topics").EnumerateArray());

    private static string? GetTopicName(JsonElement topic) =>
        topic.GetProperty("topic").GetString();

    private static int GetTopicId(JsonElement overview, string topic) =>
        GetTopics(overview)
            .Single(item => GetTopicName(item) == topic)
            .GetProperty("id")
            .GetInt32();

    private static async Task<JsonElement> StartTopicAsync(
        HttpClient client,
        int? curriculumTopicId = null
    )
    {
        var response = curriculumTopicId is null
            ? await PostAsync(client, "/api/study-sessions/continue", new { })
            : await PostAsync(
                client,
                "/api/study-sessions",
                new { mode = "Topic", curriculumTopicId }
            );
        response.EnsureSuccessStatusCode();
        return await ReadJsonAsync(response);
    }

    private static async Task<JsonElement> StartReviewAsync(HttpClient client)
    {
        var response = await PostAsync(client, "/api/study-sessions", new { mode = "Review" });
        response.EnsureSuccessStatusCode();
        return await ReadJsonAsync(response);
    }

    private static async Task AnswerUnknownAsync(HttpClient client, JsonElement session)
    {
        var question = session.GetProperty("question");
        var response = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers",
            new
            {
                position = question.GetProperty("position").GetInt32(),
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex = (int?)null,
                writtenAnswer = (string?)null,
            }
        );
        response.EnsureSuccessStatusCode();
    }

    private static async Task<JsonElement> AnswerUnknownAndReadSessionAsync(
        HttpClient client,
        JsonElement session
    )
    {
        var question = session.GetProperty("question");
        var response = await PostAsync(
            client,
            $"/api/study-sessions/{session.GetProperty("sessionId").GetGuid()}/answers",
            new
            {
                position = question.GetProperty("position").GetInt32(),
                wordId = question.GetProperty("wordId").GetInt32(),
                selectedIndex = (int?)null,
                writtenAnswer = (string?)null,
            }
        );
        response.EnsureSuccessStatusCode();
        var body = await ReadJsonAsync(response);
        return body.GetProperty("session").Clone();
    }

    private static async Task<HttpResponseMessage> PostAsync<T>(
        HttpClient client,
        string path,
        T body
    )
    {
        var token = await client.GetFromJsonAsync<JsonElement>("/api/auth/antiforgery");
        using var request = new HttpRequestMessage(HttpMethod.Post, path)
        {
            Content = JsonContent.Create(body),
        };
        request.Headers.Add("X-XSRF-TOKEN", token.GetProperty("token").GetString());
        return await client.SendAsync(request);
    }

    private static async Task<HttpResponseMessage> DeleteAsync(HttpClient client, string path)
    {
        var token = await client.GetFromJsonAsync<JsonElement>("/api/auth/antiforgery");
        using var request = new HttpRequestMessage(HttpMethod.Delete, path);
        request.Headers.Add("X-XSRF-TOKEN", token.GetProperty("token").GetString());
        return await client.SendAsync(request);
    }

    private static async Task<JsonElement> ReadJsonAsync(HttpResponseMessage response)
    {
        using var document = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        return document.RootElement.Clone();
    }

    private HttpClient CreateClient()
    {
        var client = factory.CreateClient();
        var number = Interlocked.Increment(ref _clientNumber);
        client.DefaultRequestHeaders.Add(
            "X-Forwarded-For",
            $"11.{number / 65536 % 256}.{number / 256 % 256}.{number % 256}"
        );
        return client;
    }
}
