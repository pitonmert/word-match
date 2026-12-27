import XCTest

final class StudyFlowTests: XCTestCase {
    func testWrittenAnswerDifference() {
        typealias Segment = WrittenAnswerDifference.Segment
        func check(_ answer: String, _ expected: [Segment], accepted: [String] = ["healthy"],
                   file: StaticString = #filePath, line: UInt = #line) {
            let difference = WrittenAnswerDifference.compare(answer, acceptedAnswers: accepted)
            XCTAssertEqual(difference.segments, expected, file: file, line: line)
            XCTAssertEqual(difference.givenSegments.map(\.text).joined(), answer, file: file, line: line)
            XCTAssertEqual(difference.givenSegments, expected.filter { $0.kind != .inserted }, file: file, line: line)
            if let matched = difference.matchedAnswer {
                XCTAssertTrue(accepted.contains(matched), file: file, line: line)
                XCTAssertEqual(difference.correctedSegments.map(\.text).joined(), matched, file: file, line: line)
                XCTAssertEqual(difference.correctedSegments.map(\.kind),
                               expected.filter { $0.kind != .removed }.map(\.kind), file: file, line: line)
            } else {
                XCTAssertTrue(difference.correctedSegments.isEmpty, file: file, line: line)
            }
        }

        check("health", [.init(text: "health", kind: .unchanged), .init(text: "y", kind: .inserted)])
        check("healthyy", [.init(text: "healthy", kind: .unchanged), .init(text: "y", kind: .removed)])
        check("healthi", [.init(text: "health", kind: .unchanged), .init(text: "i", kind: .removed),
                          .init(text: "y", kind: .inserted)])
        check("healhty", [.init(text: "heal", kind: .unchanged), .init(text: "ht", kind: .removed),
                          .init(text: "th", kind: .inserted), .init(text: "y", kind: .unchanged)])
        check("different", [.init(text: "differen", kind: .unchanged), .init(text: "t", kind: .removed),
                            .init(text: "ce", kind: .inserted)], accepted: ["difference"])
        let comparison = WrittenAnswerDifference.compare("different", acceptedAnswers: ["distance", "difference"])
        XCTAssertEqual(comparison.matchedAnswer, "difference")
        XCTAssertEqual(comparison.correctedSegments, [.init(text: "differen", kind: .unchanged),
                                                       .init(text: "ce", kind: .inserted)])
        XCTAssertNil(WrittenAnswerDifference.compare("bat", acceptedAnswers: ["cat", "hat"]).matchedAnswer)
        check("strong", [.init(text: "strong", kind: .removed)])
        check("beautiful", [.init(text: "beautiful", kind: .removed)])
        check("HEALTH", [.init(text: "HEALTH", kind: .unchanged), .init(text: "y", kind: .inserted)],
              accepted: ["healthy", "well"])
        check("bat", [.init(text: "bat", kind: .removed)], accepted: ["cat", "hat"])
        check("cafè", [.init(text: "caf", kind: .unchanged), .init(text: "è", kind: .removed),
                       .init(text: "é", kind: .inserted)], accepted: ["café"])
    }

    @MainActor
    func testAppStaysInPortraitWhenDeviceRotates() async throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try await signIn(scenario: "topics")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["study.topic.1"].waitForExistence(timeout: 8))
        XCTAssertLessThan(app.frame.width, app.frame.height)
        tap("Başla", in: app)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 8))
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(app.buttons["study.option.0"].exists)
        XCTAssertLessThan(app.frame.width, app.frame.height)
    }

    @MainActor
    func testTopicNavigationAndReplacement() async throws {
        let app = try await signIn(scenario: "topics")
        XCTAssertTrue(app.buttons["study.topic.1"].waitForExistence(timeout: 8))
        capture("carousel-first", in: app)
        XCTAssertFalse(app.staticTexts["Başla"].exists)
        XCTAssertFalse(app.staticTexts["1 / 3"].exists)
        let carousel = app.scrollViews["study.topics"]
        XCTAssertFalse(app.buttons["study.previousTopic"].exists)
        XCTAssertFalse(app.buttons["study.nextTopic"].exists)
        carousel.swipeLeft()
        XCTAssertTrue(app.buttons["study.topic.2"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("carousel-middle", in: app)
        carousel.swipeLeft()
        XCTAssertTrue(app.buttons["study.topic.3"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        carousel.swipeRight()
        XCTAssertTrue(app.buttons["study.topic.2"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        carousel.swipeRight()
        XCTAssertTrue(app.buttons["study.topic.1"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Başla", in: app)
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["Devam et"].waitForExistence(timeout: 8))
        app.scrollViews["study.topics"].swipeLeft()
        XCTAssertTrue(app.buttons["study.topic.2"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("carousel-second", in: app)
        tap("Başla", in: app)
        XCTAssertFalse(app.buttons["Konuyu değiştir"].exists)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["study.topic.2"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        tap("Tüm konular", in: app)
        let topicRow = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Hayvanlar")).firstMatch
        XCTAssertTrue(topicRow.waitForExistence(timeout: 5))
        topicRow.tap()
        XCTAssertTrue(app.buttons["Devam et"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Devam et", in: app)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["study.topic.1"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    @MainActor
    func testUnansweredTopicDoesNotChangeReturnTarget() async throws {
        let app = try await signIn(scenario: "empty-topic")
        let original = app.buttons["study.topic.1"]
        let other = app.buttons["study.topic.2"]
        let carousel = app.scrollViews["study.topics"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        carousel.swipeLeft()
        XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Başla", in: app)
        tap("Kapat", in: app)
        XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(other.label, "Başla")
        tap("study.returnToTopic", in: app)
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(original.label, "Başla")
        tap("Başla", in: app)
        tap("study.option.0", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        for _ in 0..<10 {
            if try await counts().answers == 1 { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(original.label, "Devam et")

        carousel.swipeLeft()
        XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Başla", in: app)
        tap("Kapat", in: app)
        XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(other.label, "Başla")
        tap("study.returnToTopic", in: app)
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(original.label, "Devam et")
    }

    @MainActor
    func testTopicResumesAfterReviewAndReviewStartsFresh() async throws {
        let app = try await signIn(scenario: "topics")
        _ = try await fixture("review-availability", method: "POST", body: ["available": "true"])
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["study.review.tab"].waitForExistence(timeout: 8))
        tap("Başla", in: app)
        tap("study.option.0", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        for _ in 0..<10 {
            if try await counts().answers == 1 { break }
            try await Task.sleep(for: .seconds(1))
        }
        tap("study.review.tab", in: app)
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["study.topic.1"].waitForExistence(timeout: 8))
        tap("Devam et", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        tap("study.review.tab", in: app)
        XCTAssertEqual(app.buttons["study.review.start"].label, "Pekiştir")
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testEqualTopicCardSizes() async throws {
        let app = try await signIn(scenario: "card-layout")
        let first = app.descendants(matching: .any)["study.topic.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let expected = first.frame
        XCTAssertEqual(expected.midY, app.frame.midY, accuracy: 1)
        XCTAssertEqual(expected.midX, app.frame.midX, accuracy: 1)
        XCTAssertEqual(first.value as? String, "Tüm konular tamamlandı")
        XCTAssertTrue(app.buttons["study.review.tab"].exists)
        let carousel = app.scrollViews["study.topics"]
        capture("equal-review", in: app)

        for id in 1...4 {
            carousel.swipeLeft()
            let card = app.descendants(matching: .any)["study.topic.\(id)"]
            XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(card.frame.width, expected.width, accuracy: 1)
            XCTAssertEqual(card.frame.height, expected.height, accuracy: 1)
            XCTAssertEqual(card.frame.minY, expected.minY, accuracy: 1)
            XCTAssertFalse(app.staticTexts["1 soru tekrar bekliyor"].exists)
            capture("equal-card-\(id)", in: app)
        }

        let completed = app.descendants(matching: .any)["study.topic.4"]
        XCTAssertTrue((completed.value as? String)?.contains("Tamamlandı") == true)
        XCTAssertTrue((completed.value as? String)?.contains("A1, yüzde 100, 4 / 4 soru") == true)
        XCTAssertFalse(app.staticTexts["Tamamlandı"].exists)
    }

    @MainActor
    func testEqualTopicCardSizesAtAccessibilityTextSize() async throws {
        let app = try await signIn(scenario: "card-layout", launchArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let first = app.descendants(matching: .any)["study.topic.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let expected = first.frame
        let viewport = app.scrollViews.firstMatch
        let reviewSurface = app.descendants(matching: .any)["study.review.surface"]
        XCTAssertTrue(reviewSurface.exists)
        XCTAssertLessThanOrEqual(viewport.frame.maxY, reviewSurface.frame.minY)
        let visibleCarousel = viewport.frame.intersection(app.scrollViews["study.topics"].frame)
        XCTAssertFalse(visibleCarousel.isEmpty)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: visibleCarousel.minX + visibleCarousel.width * 0.82, dy: visibleCarousel.midY))
        let end = origin.withOffset(CGVector(dx: visibleCarousel.minX + visibleCarousel.width * 0.18, dy: visibleCarousel.midY))

        for id in 1...4 {
            start.press(forDuration: 0.05, thenDragTo: end)
            let card = app.descendants(matching: .any)["study.topic.\(id)"]
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            XCTAssertEqual(card.frame.width, expected.width, accuracy: 1)
            XCTAssertEqual(card.frame.height, expected.height, accuracy: 1)
        }
        capture("equal-cards-accessibility", in: app)
        let collapsed = reviewSurface.frame
        tap("study.review.tab", in: app)
        let startReview = app.buttons["study.review.start"]
        XCTAssertTrue(startReview.waitForExistence(timeout: 5))
        XCTAssertTrue(startReview.isHittable)
        XCTAssertTrue(app.scrollViews["study.review.prompt"].exists)
        XCTAssertEqual(reviewSurface.frame.height, collapsed.height, accuracy: 1)
        XCTAssertEqual(reviewSurface.frame.maxY, collapsed.maxY, accuracy: 1)
        capture("review-panel-accessibility", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(startReview.waitForNonExistence(timeout: 5))
        XCTAssertEqual(reviewSurface.frame, collapsed)
    }

    @MainActor
    func testCatalogFilters() async throws {
        let app = try await signIn(scenario: "topics")
        tap("Kelimeler", in: app)
        let cat = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "kedi")).firstMatch
        let go = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "gitmek")).firstMatch
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        XCTAssertTrue(go.exists)
        tap("catalog.topic", in: app)
        tap("Hayvanlar", in: app)
        XCTAssertTrue(go.waitForNonExistence(timeout: 5))
        XCTAssertTrue(cat.exists)
        tap("catalog.level", in: app)
        tap("A2", in: app)
        XCTAssertTrue(go.waitForExistence(timeout: 5))
        XCTAssertFalse(cat.exists)
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["Başla"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCatalogSearchAndDetails() async throws {
        let app = try await signIn(scenario: "topics")
        tap("Kelimeler", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("gitmek")
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "gitmek")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let past = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value == %@", "went", "went"
        )).firstMatch
        XCTAssertTrue(past.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["cat"].exists)
    }

    @MainActor
    func testTopicResultsAndReviewFromHome() async throws {
        let app = try await signIn(scenario: "study")
        tap("Başla", in: app)
        XCTAssertTrue(app.staticTexts["cat"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.results.Correct"].exists)
        XCTAssertFalse(app.buttons["Şimdi yazamam"].exists)
        let reveal = app.buttons["Cevabı göster"]
        XCTAssertFalse(reveal.exists)
        let choiceFrame = app.buttons["study.option.0"].frame
        tap("study.report", in: app)
        let beforeAnswer = try await counts()
        XCTAssertEqual(beforeAnswer.antiforgeryRequests, 2)

        app.buttons["study.option.0"].doubleTap()
        let correctOption = app.descendants(matching: .any)["study.optionResult.0"]
        XCTAssertTrue(correctOption.waitForExistence(timeout: 8))
        XCTAssertEqual(correctOption.frame.minY, choiceFrame.minY, accuracy: 1)
        XCTAssertEqual(correctOption.value as? String, "Doğru")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(correctOption.exists, "Marked questions must remain on screen.")
        let afterAnswer = try await counts()
        XCTAssertEqual(afterAnswer.answers, 1)
        XCTAssertEqual(afterAnswer.antiforgeryRequests, beforeAnswer.antiforgeryRequests)
        XCTAssertEqual(afterAnswer.sessionReads, beforeAnswer.sessionReads)
        tap("Sonraki soru", in: app)
        let writtenAnswer = app.textFields["study.writtenAnswer"]
        XCTAssertTrue(writtenAnswer.waitForExistence(timeout: 8))
        let afterAdvance = try await counts()
        XCTAssertEqual(afterAdvance, afterAnswer)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        capture("written-empty", in: app)
        app.typeText("draft")
        XCTAssertTrue(app.buttons["Cevabı gönder"].isHittable)
        XCTAssertTrue(app.buttons["Şimdi yazamam"].exists)
        let submitFrame = app.buttons["Cevabı gönder"].frame
        let writtenViewport = app.scrollViews.firstMatch.frame.height
        let prompt = app.staticTexts["Bir şeyi olabildiğince açık ve anlaşılır bir biçimde ifade etmek"]
        let promptY = prompt.frame.minY
        capture("written", in: app)
        XCTAssertTrue(reveal.isHittable)
        reveal.tap()
        let revealed = app.staticTexts["explain"]
        XCTAssertTrue(revealed.waitForExistence(timeout: 8))
        let revealStatus = app.descendants(matching: .any)["study.writtenFeedback"]
        XCTAssertEqual(revealStatus.label, "Cevap gösterildi")
        XCTAssertTrue(app.staticTexts["Doğru cevap"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(prompt.frame.minY, promptY, accuracy: 1)
        XCTAssertEqual(app.buttons["Bitir"].frame.midY, submitFrame.midY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(app.scrollViews.firstMatch.frame.height - writtenViewport, 44)
        XCTAssertFalse(app.buttons["Şimdi yazamam"].exists)
        capture("revealed", in: app)
        tap("Bitir", in: app)

        assertSimpleCompletion(in: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        XCTAssertFalse(app.buttons["study.results.continue"].exists)
        tap("Ana ekrana dön", in: app)
        tap("study.review.tab", in: app)
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        let field = app.textFields["study.writtenAnswer"]
        field.tap()
        field.typeText("explain")
        tap("Cevabı gönder", in: app)
        tap("Bitir", in: app)
        assertSimpleCompletion(in: app)
        tap("Ana ekrana dön", in: app)
        XCTAssertTrue(app.buttons["Hesap"].waitForExistence(timeout: 8))
        let state = try await counts()
        XCTAssertEqual(state.answers, 3)
        XCTAssertEqual(state.releases, 2)
        XCTAssertEqual(state.antiforgeryRequests, beforeAnswer.antiforgeryRequests)
        XCTAssertEqual(state.antiforgeryRejections, 0)
    }

    @MainActor
    func testCloseShowsPendingProgressAndAllowsNavigationDuringRefresh() async throws {
        let app = try await signIn(scenario: "group-progress")
        tap("Başla", in: app)
        XCTAssertFalse(app.buttons["Cevabı göster"].exists)
        tap("study.option.0", in: app)
        XCTAssertTrue(app.staticTexts["dog"].waitForExistence(timeout: 5))
        tap("Kapat", in: app)
        let card = app.buttons["study.topic.1"]
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        XCTAssertTrue((card.value as? String)?.contains("yüzde 25, 1 / 4 soru") == true)
        XCTAssertTrue(app.buttons["Tüm konular"].isEnabled)
        app.scrollViews["study.topics"].swipeLeft()
        let next = app.buttons["study.topic.2"]
        XCTAssertTrue(next.waitForExistence(timeout: 3))
        _ = try await fixture("reconnect", method: "POST")
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let synced = try await counts()
        XCTAssertEqual(synced.answers, 1)
        tap("Kaldığın yere dön", in: app)
        XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue((card.value as? String)?.contains("yüzde 25, 1 / 4 soru") == true)
    }

    @MainActor
    func testPackagedQuestionsAdvanceOfflineAndQueueSurvivesRelaunch() async throws {
        let app = try await signIn(scenario: "queued")
        tap("Başla", in: app)
        app.buttons["study.option.0"].doubleTap()
        let field = app.textFields["study.writtenAnswer"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeText("EXPLAIN")
        tap("Cevabı gönder", in: app)
        let feedback = app.descendants(matching: .any)["study.writtenFeedback"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        XCTAssertEqual(feedback.label, "EXPLAIN")
        tap("Bitir", in: app)
        assertSimpleCompletion(in: app)
        let pending = app.staticTexts["Cevaplar eşitleniyor…"]
        XCTAssertTrue(pending.exists)
        let offline = try await counts()
        XCTAssertEqual(offline.answers, 0)

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        tap("Devam et", in: app)
        XCTAssertTrue(pending.waitForExistence(timeout: 6))
        assertSimpleCompletion(in: app)
        let resultY = app.staticTexts["Çalışma tamamlandı"].frame.minY
        let homeY = app.buttons["Ana ekrana dön"].frame.midY
        let pendingViewport = app.scrollViews.firstMatch.frame.height
        XCTAssertFalse(app.buttons["study.results.continue"].exists)
        _ = try await fixture("reconnect", method: "POST")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 15))
        assertSimpleCompletion(in: app)
        XCTAssertEqual(app.staticTexts["Çalışma tamamlandı"].frame.minY, resultY, accuracy: 1)
        XCTAssertEqual(app.buttons["Ana ekrana dön"].frame.midY, homeY, accuracy: 1)
        XCTAssertEqual(pendingViewport, app.scrollViews.firstMatch.frame.height, accuracy: 1)
        let synced = try await counts()
        XCTAssertEqual(synced.answers, 2)
    }

    @MainActor
    func testEndOfSessionRetrySurvivesRelaunchAndSyncsEveryAttemptOnce() async throws {
        let app = try await signIn(scenario: "end-retry")
        tap("Başla", in: app)
        tap("study.option.1", in: app)
        tap("Sonraki soru", in: app)
        XCTAssertFalse(app.buttons["Şimdi yazamam"].exists)
        tap("Cevabı göster", in: app)
        tap("Tekrar dene", in: app)

        let remaining = app.staticTexts["study.retry.remaining"]
        XCTAssertTrue(remaining.waitForExistence(timeout: 5))
        XCTAssertEqual(remaining.label, "Yeniden dene")
        tap("study.option.1", in: app)
        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        tap("Devam et", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        XCTAssertEqual(remaining.label, "Yeniden dene")
        app.typeText("explain")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 5))
        XCTAssertEqual(remaining.label, "Yeniden dene")
        tap("study.option.0", in: app)
        tap("Bitir", in: app)

        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["study.results.Correct"].exists)
        let pending = app.staticTexts["Cevaplar eşitleniyor…"]
        XCTAssertTrue(pending.exists)
        let offline = try await counts()
        XCTAssertEqual(offline.answers, 0)
        _ = try await fixture("reconnect", method: "POST")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 45))
        let synced = try await counts()
        XCTAssertEqual(synced.answers, 5)
    }

    @MainActor
    func testQuestionReportsAreSavedOfflineWithTheDisplayedAttempt() async throws {
        let app = try await signIn(scenario: "end-retry")
        tap("Başla", in: app)
        let flag = app.buttons["study.report"]
        tap("study.option.1", in: app)
        XCTAssertTrue(app.buttons["Sonraki soru"].waitForExistence(timeout: 5))
        tap("study.report", in: app)
        XCTAssertEqual(flag.value as? String, "Gönderilmeyi bekliyor")
        XCTAssertFalse(flag.isEnabled)
        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        app.typeText("my draft")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        tap("study.report", in: app)
        XCTAssertEqual(flag.value as? String, "Gönderilmeyi bekliyor")
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(app.textFields["study.writtenAnswer"].value as? String, "my draft")
        tap("Cevabı göster", in: app)
        tap("Tekrar dene", in: app)
        XCTAssertTrue(app.staticTexts["study.retry.remaining"].waitForExistence(timeout: 5))
        tap("study.report", in: app)
        XCTAssertFalse(flag.isEnabled)
        app.terminate()
        app.launch()
        tap("Devam et", in: app)
        XCTAssertTrue(flag.waitForExistence(timeout: 5))
        XCTAssertEqual(flag.value as? String, "Gönderilmeyi bekliyor")
        _ = try await fixture("reconnect", method: "POST")
        var reports: [ReportCapture] = []
        for _ in 0..<25 {
            reports = try JSONDecoder().decode([ReportCapture].self, from: await fixture("reports"))
            if reports.count == 3 { break }
            try await Task.sleep(for: .seconds(2))
        }
        XCTAssertEqual(reports.count, 3)
        let choice = try XCTUnwrap(reports.first { $0.position == 0 })
        XCTAssertEqual(choice.selectedIndex, 1)
        XCTAssertEqual(choice.outcome, "Wrong")
        let draft = try XCTUnwrap(reports.first { $0.position == 1 })
        XCTAssertEqual(draft.draft, "my draft")
        XCTAssertNil(draft.outcome)
        XCTAssertTrue(reports.contains { $0.position == 2 && $0.outcome == nil })
        XCTAssertTrue(app.staticTexts["study.retry.remaining"].exists)
    }

    private struct ReportCapture: Decodable {
        let position: Int
        let selectedIndex: Int?
        let outcome: String?
        let draft: String?
    }

    @MainActor
    func testMixedSessionUsesReviewAndRepairsWrongAnswerInOneFlow() async throws {
        let app = try await signIn(scenario: "mixed")
        tap("Başla", in: app)
        XCTAssertFalse(app.images["study.reinforcement"].exists)
        XCTAssertTrue(app.images["study.normal"].exists)
        XCTAssertEqual(app.staticTexts["study.stage"].label, "Pratik")
        let closeFrame = app.buttons["Kapat"].frame
        let reportFrame = app.buttons["study.report"].frame
        tap("study.option.1", in: app)
        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        app.typeText("cat")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.staticTexts["dog"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.images["study.reinforcement"].exists)
        XCTAssertEqual(app.staticTexts["study.stage"].label, "Pekiştirme")
        XCTAssertEqual(app.images["study.reinforcement"].label, "Pekiştirme")
        XCTAssertEqual(app.buttons["Kapat"].frame, closeFrame)
        XCTAssertEqual(app.buttons["study.report"].frame, reportFrame)

        tap("study.option.0", in: app)
        tap("Tekrar dene", in: app)
        XCTAssertTrue(app.staticTexts["study.retry.remaining"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["cat"].exists)
        XCTAssertFalse(app.images["study.reinforcement"].exists)
        XCTAssertTrue(app.images["study.retry"].exists)
        XCTAssertEqual(app.images["study.retry"].label, "Yeniden dene")
        XCTAssertEqual(app.buttons["Kapat"].frame, closeFrame)
        XCTAssertEqual(app.buttons["study.report"].frame, reportFrame)
        tap("study.option.0", in: app)
        tap("Bitir", in: app)
        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 8))
        for _ in 0..<10 {
            if try await counts().answers == 4 { break }
            try await Task.sleep(for: .seconds(1))
        }
        let synced = try await counts()
        XCTAssertEqual(synced.answers, 4)
    }

    @MainActor
    func testTopicCardPositionIsIndependentOfReviewAvailability() async throws {
        let app = try await signIn(scenario: "separate")
        let card = app.buttons["study.topic.1"]
        let tab = app.buttons["study.review.tab"]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        XCTAssertTrue(card.exists)
        let initialFrame = card.frame
        XCTAssertEqual(initialFrame.midY, app.frame.midY, accuracy: 1)
        XCTAssertEqual(initialFrame.midX, app.frame.midX, accuracy: 1)

        _ = try await fixture("review-availability", method: "POST", body: ["available": "false"])
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(tab.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.review.start"].exists)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.frame, initialFrame)

        _ = try await fixture("review-availability", method: "POST", body: ["available": "true"])
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        XCTAssertEqual(card.frame, initialFrame)
    }

    @MainActor
    func testInterruptedReviewStartsFreshAndCompletedReviewIsReleased() async throws {
        let app = try await signIn(scenario: "separate")
        let card = app.buttons["study.topic.1"]
        let tab = app.buttons["study.review.tab"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        let initialFrame = card.frame
        tap("study.review.tab", in: app)
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        XCTAssertEqual(card.frame, initialFrame)
        XCTAssertFalse(app.descendants(matching: .any)["study.topic.0"].exists)
        tap("study.review.tab", in: app)
        XCTAssertEqual(app.buttons["study.review.start"].label, "Pekiştir")
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        app.typeText("explain")
        tap("Cevabı gönder", in: app)
        tap("Bitir", in: app)
        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 8))
        for _ in 0..<10 {
            if try await counts().answers == 1 { break }
            try await Task.sleep(for: .seconds(1))
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        XCTAssertTrue(tab.waitForNonExistence(timeout: 8))
        XCTAssertEqual(card.frame, initialFrame)
        let state = try await counts()
        XCTAssertEqual(state.answers, 1)
        XCTAssertEqual(state.reviewBatches, 2)
        XCTAssertEqual(state.releases, 1)
    }

    @MainActor
    func testSeparateReviewFromHomeAndTopicCompletion() async throws {
        let app = try await signIn(scenario: "separate")
        let card = app.buttons["study.topic.1"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        let initialFrame = card.frame
        XCTAssertEqual(initialFrame.midY, app.frame.midY, accuracy: 1)
        XCTAssertEqual(initialFrame.midX, app.frame.midX, accuracy: 1)
        XCTAssertFalse(app.descendants(matching: .any)["study.topic.0"].exists)
        let tab = app.buttons["study.review.tab"]
        let surface = app.descendants(matching: .any)["study.review.surface"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        let collapsed = surface.frame
        XCTAssertGreaterThanOrEqual(collapsed.minY, initialFrame.maxY + 12)
        XCTAssertEqual(tab.frame.maxX, app.frame.maxX, accuracy: 1)
        capture("review-collapsed", in: app)
        tap("study.review.tab", in: app)
        let startReview = app.buttons["study.review.start"]
        XCTAssertTrue(startReview.waitForExistence(timeout: 5))
        let expanded = surface.frame
        XCTAssertGreaterThan(expanded.width, collapsed.width)
        XCTAssertGreaterThanOrEqual(expanded.minY, initialFrame.maxY + 12)
        XCTAssertEqual(expanded.height, collapsed.height, accuracy: 1)
        XCTAssertEqual(expanded.maxX, collapsed.maxX, accuracy: 1)
        XCTAssertEqual(expanded.maxY, collapsed.maxY, accuracy: 1)
        let description = app.staticTexts["Daha önce çalıştığın kelimeleri pekiştirmek ister misin?"]
        XCTAssertTrue(description.exists)
        description.tap()
        XCTAssertTrue(startReview.exists)
        XCTAssertFalse(app.staticTexts["Pekiştirme"].exists)
        capture("review-expanded", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(startReview.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.frame, initialFrame)
        XCTAssertEqual(surface.frame, collapsed)
        tap("Başla", in: app)

        XCTAssertEqual(app.staticTexts["study.stage"].label, "Pratik")
        tap("study.option.1", in: app)
        tap("Tekrar dene", in: app)
        XCTAssertEqual(app.staticTexts["study.retry.remaining"].label, "Yeniden dene")
        tap("study.option.0", in: app)
        tap("Bitir", in: app)

        assertSimpleCompletion(in: app)
        XCTAssertFalse(app.buttons["Pekiştir"].exists)
        tap("Ana ekrana dön", in: app)
        XCTAssertTrue(app.buttons["study.review.tab"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["study.topic.1"].exists)
        XCTAssertFalse(app.buttons["study.option.0"].exists)
    }

    @MainActor
    func testQueuedReviewDoesNotAppendARetry() async throws {
        let app = try await signIn(scenario: "review-retry")
        tap("study.review.tab", in: app)
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Şimdi yazamam"].exists)
        tap("Cevabı göster", in: app)
        XCTAssertFalse(app.buttons["Tekrar dene"].exists)
        tap("Bitir", in: app)
        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testAllCorrectSkipsTheRetryRound() async throws {
        let app = try await signIn(scenario: "end-retry-correct")
        XCTAssertTrue(app.buttons["Başla"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.review.tab"].exists)
        tap("Başla", in: app)
        tap("study.option.0", in: app)
        XCTAssertFalse(app.buttons["Sonraki soru"].exists)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        app.typeText("explain")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Bitir"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(app.buttons["Bitir"].exists)
        tap("Bitir", in: app)
        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["study.retry.remaining"].exists)
        XCTAssertFalse(app.buttons["study.results.Correct"].exists)
    }

    @MainActor
    func testCorrectWrittenAnswerAutomaticallyAdvancesWithKeyboardOpen() async throws {
        let app = try await signIn(scenario: "consecutive-writing")
        tap("Başla", in: app)
        let field = app.textFields["study.writtenAnswer"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let editorY = field.frame.minY
        let actionY = app.buttons["Cevabı gönder"].frame.midY
        app.typeText("domestic cat")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.staticTexts["köpek"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertTrue(field.exists)
        XCTAssertFalse(app.buttons["Cevabı gönder"].isEnabled)
        XCTAssertEqual(field.frame.minY, editorY, accuracy: 1)
        XCTAssertEqual(app.buttons["Cevabı gönder"].frame.midY, actionY, accuracy: 1)
        app.typeText("horse")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Sonraki soru"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(app.staticTexts["köpek"].exists)
        XCTAssertTrue(app.buttons["Sonraki soru"].exists)
    }

    @MainActor
    func testCorrectAnswerAtRoundBoundaryRequiresManualAdvance() async throws {
        let app = try await signIn(scenario: "end-retry-correct")
        tap("Başla", in: app)
        tap("study.option.1", in: app)
        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 5))
        app.typeText("explain")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Tekrar dene"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(app.buttons["Tekrar dene"].exists)
        XCTAssertFalse(app.staticTexts["study.retry.remaining"].exists)
        tap("Tekrar dene", in: app)
        XCTAssertTrue(app.staticTexts["study.retry.remaining"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testRejectedAntiforgeryTokenRefreshesBeforeSavingAnswer() async throws {
        let app = try await signIn(scenario: "study")
        tap("Başla", in: app)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 8))
        let start = try await counts()
        _ = try await fixture("invalidate-antiforgery", method: "POST")

        tap("study.option.0", in: app)
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 8))
        let refreshed = try await counts()
        XCTAssertEqual(refreshed.antiforgeryRequests, start.antiforgeryRequests + 1)
        XCTAssertEqual(refreshed.antiforgeryRejections, 1)
        XCTAssertEqual(refreshed.answers, 1)
        XCTAssertEqual(refreshed.sessionReads, start.sessionReads)

        tap("Cevabı göster", in: app)
        XCTAssertTrue(app.buttons["Bitir"].waitForExistence(timeout: 8))
        let finished = try await counts()
        XCTAssertEqual(finished.antiforgeryRequests, refreshed.antiforgeryRequests)
        XCTAssertEqual(finished.antiforgeryRejections, 1)
        XCTAssertEqual(finished.answers, 2)
    }

    @MainActor
    func testKeyboardStaysOpenBetweenWrittenQuestions() async throws {
        let app = try await signIn(scenario: "consecutive-writing")
        tap("Başla", in: app)
        let field = app.textFields["study.writtenAnswer"]
        let feedback = app.descendants(matching: .any)["study.writtenFeedback"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(app.buttons["Cevabı göster"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["Şimdi yazamam"].frame.height, 44)
        tap("study.report", in: app)
        app.typeText("domestic cat ")
        let editorX = field.frame.midX
        let editorY = field.frame.minY
        let actionY = app.buttons["Cevabı gönder"].frame.midY
        let prompt = app.staticTexts["kedi"]
        let promptY = prompt.frame.minY
        let questionCenter = (prompt.frame.midY + field.frame.midY) / 2
        XCTAssertEqual(questionCenter, app.scrollViews.firstMatch.frame.midY, accuracy: 24)
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Sonraki soru"].waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(feedback.label, "domestic cat ")
        XCTAssertEqual(feedback.value as? String, "Doğru")
        XCTAssertEqual(feedback.frame.midX, editorX, accuracy: 1)
        XCTAssertEqual(feedback.frame.minY, editorY, accuracy: 1)
        XCTAssertEqual(app.buttons["Sonraki soru"].frame.midY, actionY, accuracy: 1)
        XCTAssertEqual(app.staticTexts["kedi"].frame.minY, promptY, accuracy: 1)
        XCTAssertFalse(app.staticTexts["Kabul edilen cevaplar"].exists)
        XCTAssertFalse(app.staticTexts["Doğru cevap"].exists)

        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.staticTexts["köpek"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(field.frame.minY, editorY, accuracy: 1)
        XCTAssertEqual(app.staticTexts["köpek"].frame.minY, promptY, accuracy: 1)
        XCTAssertFalse(app.buttons["Cevabı gönder"].isEnabled)
        let wrongAnswerViewport = app.scrollViews.firstMatch.frame.height
        app.typeText("do\n")
        XCTAssertTrue(app.buttons["Sonraki soru"].waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(feedback.label, "do")
        XCTAssertEqual(feedback.value as? String, "Yanlış")
        XCTAssertFalse(app.buttons["Cevabı göster"].exists)
        XCTAssertFalse(app.buttons["Şimdi yazamam"].exists)
        XCTAssertEqual(feedback.frame.midX, editorX, accuracy: 1)
        XCTAssertEqual(feedback.frame.minY, editorY, accuracy: 1)
        XCTAssertTrue(app.staticTexts["Doğru cevap"].exists)
        XCTAssertTrue(app.staticTexts["dog"].exists)
        XCTAssertEqual(app.buttons["Sonraki soru"].frame.midY, actionY, accuracy: 1)
        XCTAssertEqual(app.staticTexts["köpek"].frame.minY, promptY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(app.scrollViews.firstMatch.frame.height - wrongAnswerViewport, 44)
        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.staticTexts["kuş"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.typeText("bird")
        XCTAssertEqual(field.value as? String, "bird")
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["study.option.0"].waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        let state = try await counts()
        XCTAssertEqual(state.answers, 3)
    }

    @MainActor
    func testWrittenAlternativesWrapBelowTheAnswerAtAccessibilityTextSize() async throws {
        let app = try await signIn(scenario: "written-alternatives", launchArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        tap("Başla", in: app)
        let field = app.textFields["study.writtenAnswer"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.typeText("horse")
        let editorY = field.frame.minY
        let actionY = app.buttons["Cevabı gönder"].frame.midY
        tap("Cevabı gönder", in: app)

        let feedback = app.descendants(matching: .any)["study.writtenFeedback"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 8))
        XCTAssertEqual(feedback.label, "horse")
        XCTAssertEqual(feedback.frame.minY, editorY, accuracy: 1)
        XCTAssertEqual(app.buttons["Sonraki soru"].frame.midY, actionY, accuracy: 1)
        let heading = app.staticTexts["Kabul edilen cevaplar"]
        let firstAnswer = app.staticTexts["cat"]
        let lastAnswer = app.staticTexts["domestic short-haired cat"]
        XCTAssertTrue(heading.exists)
        XCTAssertTrue(firstAnswer.exists)
        XCTAssertTrue(lastAnswer.exists)
        XCTAssertGreaterThanOrEqual(heading.frame.minY, feedback.frame.maxY)
        let lastAnswerY = lastAnswer.frame.minY
        XCTAssertGreaterThan(lastAnswerY, firstAnswer.frame.maxY)
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertLessThan(lastAnswer.frame.minY, lastAnswerY)
        XCTAssertTrue(lastAnswer.isHittable)
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(app.buttons["Sonraki soru"].frame.midY, actionY, accuracy: 1)

        tap("Sonraki soru", in: app)
        XCTAssertTrue(app.staticTexts["ev kedisi"].waitForExistence(timeout: 5))
        let reveal = app.buttons["Cevabı göster"]
        for _ in 0..<4 where !reveal.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(reveal.isHittable)
        let revealEditorY = field.frame.minY
        let revealActionY = app.buttons["Cevabı gönder"].frame.midY
        reveal.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(feedback.label, "Cevap gösterildi")
        XCTAssertTrue(firstAnswer.exists)
        XCTAssertTrue(lastAnswer.exists)
        XCTAssertGreaterThanOrEqual(heading.frame.minY, feedback.frame.maxY)
        XCTAssertEqual(feedback.frame.minY, revealEditorY, accuracy: 1)
        XCTAssertEqual(app.buttons["Sonraki soru"].frame.midY, revealActionY, accuracy: 1)
        XCTAssertTrue(keyboard.exists)
    }

    @MainActor
    func testFailedReadPreservesDraftAndLostAnswerDoesNotSubmitTwice() async throws {
        let app = try await signIn(scenario: "retry")
        tap("Başla", in: app)
        let field = app.textFields["study.writtenAnswer"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("example")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -10, dy: 0))
            .tap()
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(field.value as? String, "example")
        XCTAssertFalse(app.alerts["Yazma soruları ertelensin mi?"].exists)

        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Yeniden dene"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Cevabı gönder"].isEnabled)
        XCTAssertTrue(keyboard.exists)
        tap("Yeniden dene", in: app)

        XCTAssertEqual(field.value as? String, "example")
        capture("after-retry", in: app)
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.staticTexts["explain"].waitForExistence(timeout: 8))
        tap("Bitir", in: app)
        assertSimpleCompletion(in: app)
        let state = try await counts()
        XCTAssertEqual(state.answers, 2)
    }

    @MainActor
    func testRegistrationValidatesAndOpensPersistentSession() async throws {
        continueAfterFailure = false
        _ = try await fixture("reset", method: "POST", body: ["scenario": "registration"])
        let app = XCUIApplication()
        app.launch()
        tap("Hesap oluştur", in: app)
        XCTAssertTrue(app.textFields["E-posta"].waitForExistence(timeout: 8))
        tap("Giriş yap", in: app)
        XCTAssertTrue(app.textFields["E-posta veya kullanıcı adı"].waitForExistence(timeout: 5))
        tap("Hesap oluştur", in: app)

        let email = app.textFields["E-posta"]
        let username = app.textFields["Kullanıcı adı"]
        let password = app.secureTextFields["Parola"]
        email.tap()
        email.typeText("learner@example.test")
        username.tap()
        username.typeText("fixture")
        password.tap()
        password.typeText("weak")
        tap("Hesap oluştur", in: app)
        XCTAssertTrue(app.staticTexts["Parola en az 8 karakter, bir büyük harf, bir küçük harf ve bir rakam içermelidir."].waitForExistence(timeout: 5))
        let invalid = try await counts()
        XCTAssertEqual(invalid.registrations, 0)

        password.tap()
        password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Valid123")
        tap("Hesap oluştur", in: app)
        XCTAssertTrue(app.staticTexts["'fixture' kullanıcı adı zaten kullanılıyor."].waitForExistence(timeout: 8))
        let rejected = try await counts()
        XCTAssertEqual(rejected.registrations, 1)
        XCTAssertEqual(rejected.antiforgeryRequests, 1)

        username.tap()
        username.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "learner")
        tap("Hesap oluştur", in: app)
        XCTAssertTrue(app.buttons["Başla"].waitForExistence(timeout: 8))
        let registered = try await counts()
        XCTAssertEqual(registered.registrations, 2)
        XCTAssertEqual(registered.antiforgeryRequests, 2)
        tap("Hesap", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["learner"].waitForExistence(timeout: 5), app.debugDescription)

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Başla"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testLoginAndHomeErrorsKeepPrimaryActionsInPlace() async throws {
        continueAfterFailure = false
        _ = try await fixture("reset", method: "POST", body: ["scenario": "study"])
        let app = XCUIApplication()
        app.launch()
        let identifier = app.textFields["E-posta veya kullanıcı adı"]
        XCTAssertTrue(identifier.waitForExistence(timeout: 12))
        let login = app.buttons["Giriş yap"]
        let brand = app.staticTexts["Word Match"]
        let logoY = brand.frame.minY
        let loginY = login.frame.midY
        let contentCenterY = (app.scrollViews.firstMatch.frame.minY + login.frame.minY) / 2
        XCTAssertEqual(brand.frame.midY, contentCenterY, accuracy: 72)
        identifier.tap()
        identifier.typeText("fixture")
        let password = app.secureTextFields["Parola"]
        password.tap()
        password.typeText("wrong-password")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(login.isHittable)
        XCTAssertLessThan(brand.frame.minY, logoY)
        tap("Giriş yap", in: app)
        XCTAssertTrue(app.staticTexts["E-posta, kullanıcı adı veya parola hatalı."].waitForExistence(timeout: 8))
        XCTAssertEqual(brand.frame.minY, logoY, accuracy: 1)
        XCTAssertEqual(login.frame.midY, loginY, accuracy: 1)

        password.tap()
        password.typeText("fixture-password")
        tap("Giriş yap", in: app)
        let start = app.buttons["Başla"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        let startY = start.frame.midY
        let topic = app.buttons["study.topic.1"]
        let topicY = topic.frame.minY
        XCTAssertEqual(topic.frame.midY, app.scrollViews.firstMatch.frame.midY, accuracy: 55)
        _ = try await fixture("disconnect", method: "POST")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.staticTexts["Çalışma açılamadı. Yeniden dene."].waitForExistence(timeout: 8))
        XCTAssertEqual(topic.frame.minY, topicY, accuracy: 1)
        XCTAssertEqual(start.frame.midY, startY, accuracy: 1)
        _ = try await fixture("reconnect", method: "POST")
        tap("Yeniden dene", in: app)
        XCTAssertTrue(app.staticTexts["Çalışma açılamadı. Yeniden dene."].waitForNonExistence(timeout: 8))
        XCTAssertEqual(start.frame.midY, startY, accuracy: 1)
    }

    @MainActor
    func testReturnToCurrentTopicFromCarouselAndTopicList() async throws {
        let app = try await signIn(scenario: "late-topic")
        let current = app.buttons["study.topic.20"]
        let returnButton = app.buttons["study.returnToTopic"]
        let carousel = app.scrollViews["study.topics"]
        let tab = app.buttons["study.review.tab"]
        let surface = app.descendants(matching: .any)["study.review.surface"]
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let frame = current.frame
        XCTAssertFalse(returnButton.exists)

        _ = try await fixture("review-availability", method: "POST", body: ["available": "true"])
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        XCTAssertEqual(current.frame, frame)
        carousel.swipeRight()
        let previous = app.buttons["study.topic.19"]
        XCTAssertTrue(previous.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(previous.frame, frame)
        XCTAssertTrue(returnButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(returnButton.label, "Kaldığın yere dön")
        XCTAssertGreaterThanOrEqual(returnButton.frame.minY, frame.maxY + 16)
        XCTAssertLessThanOrEqual(returnButton.frame.maxY, surface.frame.minY)
        XCTAssertEqual(returnButton.frame.midX, frame.midX, accuracy: 1)
        let returnFrame = returnButton.frame
        tap("study.review.tab", in: app)
        XCTAssertLessThanOrEqual(returnFrame.maxY, surface.frame.minY)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(returnButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(returnButton.frame, returnFrame)
        tap("study.returnToTopic", in: app)
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(returnButton.exists)
        XCTAssertEqual(current.frame, frame)

        tap("Tüm konular", in: app)
        let firstTopic = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Hayvanlar")).firstMatch
        XCTAssertTrue(firstTopic.waitForExistence(timeout: 5))
        firstTopic.tap()
        XCTAssertTrue(app.buttons["study.topic.1"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("study.returnToTopic", in: app)
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(current.frame, frame)
        XCTAssertFalse(returnButton.exists)
    }

    @MainActor
    func testReturnToCurrentTopicAtAccessibilityTextSize() async throws {
        let app = try await signIn(scenario: "topics", launchArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let current = app.buttons["study.topic.1"]
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        tap("Tüm konular", in: app)
        let next = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Renkler")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(app.buttons["study.topic.2"].waitForExistence(timeout: 5))
        let returnButton = app.buttons["study.returnToTopic"]
        let viewport = app.scrollViews.firstMatch
        for _ in 0..<4 where !returnButton.isHittable {
            viewport.swipeUp()
        }
        XCTAssertTrue(returnButton.isHittable)
        returnButton.tap()
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(returnButton.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testHomeCentersLaterTopicOnLaunchAndRelaunch() async throws {
        let app = try await signIn(scenario: "late-topic")
        let card = app.buttons["study.topic.20"]
        XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(card.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertFalse(app.staticTexts["Sıradaki çalışma"].exists)
        tap("Başla", in: app)
        tap("Kapat", in: app)

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(card.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertEqual(card.label, "Devam et")
        XCTAssertFalse(app.staticTexts["Kaldığın yer"].exists)

        tap("Devam et", in: app)
        tap("study.option.1", in: app)
        XCTAssertTrue(app.buttons["Bitir"].waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(card.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertEqual(card.label, "Sonuçları gör")
    }

    @MainActor
    func testRelaunchShowsHomeBeforeResumingActiveWorkOrPendingResults() async throws {
        let app = try await signIn(scenario: "restore")
        tap("Başla", in: app)
        XCTAssertTrue(app.staticTexts["cat"].waitForExistence(timeout: 8))
        tap("Kapat", in: app)
        XCTAssertTrue(app.buttons["Devam et"].waitForExistence(timeout: 8))

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Devam et"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.option.0"].exists)
        tap("Devam et", in: app)
        XCTAssertTrue(app.staticTexts["cat"].waitForExistence(timeout: 8))
        tap("study.option.1", in: app)
        let shown = app.descendants(matching: .any)["study.optionResult.0"]
        XCTAssertTrue(shown.waitForExistence(timeout: 8))
        XCTAssertEqual(shown.value as? String, "Doğru")
        XCTAssertTrue(app.buttons["Bitir"].waitForExistence(timeout: 8))

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Sonuçları gör"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["study.topic.1"].exists)
        XCTAssertFalse(app.buttons["study.topic.2"].exists)
        XCTAssertFalse(app.buttons["study.results.Review"].exists)
        tap("Sonuçları gör", in: app)
        assertSimpleCompletion(in: app)
        tap("Ana ekrana dön", in: app)
        tap("study.review.tab", in: app)
        tap("study.review.start", in: app)
        XCTAssertTrue(app.images["study.reinforcement"].waitForExistence(timeout: 8))
        let state = try await counts()
        XCTAssertEqual(state.releases, 1)
    }

    @MainActor
    func testOfflineCompletionCanBeClosedAndRestored() async throws {
        let app = try await signIn(scenario: "offline-results")
        tap("Başla", in: app)
        tap("study.option.0", in: app)
        tap("Bitir", in: app)
        assertSimpleCompletion(in: app)
        tap("Ana ekrana dön", in: app)
        XCTAssertTrue(app.buttons["Yeniden dene"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.results.continue"].exists)
        assertSimpleCompletion(in: app)
        tap("Ana ekrana dön", in: app)
        XCTAssertTrue(app.buttons["Hesap"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["study.results.Correct"].exists)

        _ = try await fixture("reconnect", method: "POST")
        tap("Yeniden dene", in: app)
        tap("Sonuçları gör", in: app)
        assertSimpleCompletion(in: app)
    }

    @MainActor
    func testTakeoverDeferralAndExpiredSession() async throws {
        let app = try await signIn(scenario: "takeover")
        tap("Bu cihazdan devam et", in: app)
        let takeover = app.alerts["Çalışma bu cihaza aktarılsın mı?"]
        takeover.buttons["Vazgeç"].tap()
        let before = try await counts()
        XCTAssertEqual(before.takeovers, 0)
        tap("Bu cihazdan devam et", in: app)
        takeover.buttons["Devral"].tap()
        XCTAssertTrue(app.textFields["study.writtenAnswer"].waitForExistence(timeout: 8))

        XCUIDevice.shared.press(.home)
        _ = try await fixture("owner", method: "POST")
        app.activate()
        tap("Bu cihazdan devam et", in: app)
        takeover.buttons["Devral"].tap()

        let postpone = app.buttons["Şimdi yazamam"]
        XCTAssertTrue(postpone.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Diğer seçenekler"].exists)
        XCTAssertGreaterThan(postpone.frame.minY, app.textFields["study.writtenAnswer"].frame.maxY)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.typeText("draft")
        tap("Şimdi yazamam", in: app)
        let deferral = app.alerts["Yazma soruları ertelensin mi?"]
        deferral.buttons["Vazgeç"].tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["study.writtenAnswer"].value as? String, "draft")
        tap("Şimdi yazamam", in: app)
        deferral.buttons["Ertele"].tap()
        assertSimpleCompletion(in: app)
        let after = try await counts()
        XCTAssertEqual(after.takeovers, 2)
        XCTAssertEqual(after.answers, 0)

        XCUIDevice.shared.press(.home)
        _ = try await fixture("expire", method: "POST")
        app.activate()
        XCTAssertTrue(app.buttons["Giriş yap"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testLongPromptAndKeyboardAtAccessibilityTextSize() async throws {
        let app = try await signIn(scenario: "retry", launchArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        tap("Başla", in: app)
        let prompt = app.staticTexts["Bir şeyi olabildiğince açık ve anlaşılır bir biçimde ifade etmek"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(prompt.frame.height, 140)
        let field = app.textFields["study.writtenAnswer"]
        for _ in 0..<4 where !field.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        field.tap()
        field.typeText("explain")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let start = field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -10, dy: 0))
        let end = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(field.value as? String, "explain")
        XCTAssertTrue(app.buttons["Cevabı gönder"].isHittable)
        capture("large-text", in: app)
        tap("Cevabı gönder", in: app)
        XCTAssertTrue(app.buttons["Yeniden dene"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testLegacyResultsUseSimpleCompletion() async throws {
        let app = try await signIn(scenario: "visual")
        XCTAssertTrue(app.buttons["Başla"].waitForExistence(timeout: 8))
        capture("home", in: app)
        tap("Başla", in: app)
        XCTAssertTrue(app.buttons["study.option.1"].waitForExistence(timeout: 8))
        let choiceCenter = (app.staticTexts["cat"].frame.midY + app.buttons["study.option.3"].frame.midY) / 2
        XCTAssertEqual(choiceCenter, app.scrollViews.firstMatch.frame.midY, accuracy: 32)
        capture("question", in: app)
        tap("study.option.1", in: app)
        let correct = app.descendants(matching: .any)["study.optionResult.0"]
        let wrong = app.descendants(matching: .any)["study.optionResult.1"]
        XCTAssertTrue(correct.waitForExistence(timeout: 8))
        XCTAssertEqual(correct.value as? String, "Doğru")
        XCTAssertEqual(wrong.value as? String, "Yanlış")
        capture("feedback", in: app)
        tap("Bitir", in: app)
        assertSimpleCompletion(in: app)
        let title = app.staticTexts["Çalışma tamamlandı"]
        XCTAssertEqual(title.frame.midY, app.scrollViews.firstMatch.frame.midY, accuracy: 80)
        XCTAssertTrue(app.staticTexts["A1 · Hayvanlar"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Çalışma kelimesi")).firstMatch.exists)
        capture("results", in: app)
        tap("Ana ekrana dön", in: app)
        XCTAssertTrue(app.buttons["Hesap"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func assertSimpleCompletion(in app: XCUIApplication) {
        XCTAssertFalse(app.buttons["study.results.review"].exists)
        XCTAssertFalse(app.buttons["study.results.continue"].exists)
        XCTAssertTrue(app.staticTexts["Çalışma tamamlandı"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Devam et"].isHittable)
        XCTAssertTrue(app.buttons["Ana ekrana dön"].exists)
        XCTAssertFalse(app.buttons["study.results.Correct"].exists)
        XCTAssertFalse(app.buttons["study.results.Review"].exists)
        XCTAssertFalse(app.buttons["study.results.Wrong"].exists)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "visual-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func signIn(scenario: String, launchArguments: [String] = []) async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await fixture("reset", method: "POST", body: ["scenario": scenario])
        let app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()
        let identifier = app.textFields["E-posta veya kullanıcı adı"]
        XCTAssertTrue(identifier.waitForExistence(timeout: 12))
        if scenario == "visual" { capture("login", in: app) }
        identifier.tap()
        identifier.typeText("fixture")
        let password = app.secureTextFields["Parola"]
        password.tap()
        password.typeText("fixture-password")
        tap("Giriş yap", in: app)
        return app
    }

    @MainActor
    private func tap(_ label: String, in app: XCUIApplication) {
        let button = app.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 12), "Missing button: \(label)")
        for _ in 0..<4 where !button.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(button.isHittable, "Obscured button: \(label)")
        button.tap()
    }

    @MainActor
    private func counts() async throws -> Counts {
        try JSONDecoder().decode(Counts.self, from: await fixture("state"))
    }

    @MainActor
    private func fixture(_ route: String, method: String = "GET", body: [String: String]? = nil) async throws -> Data {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:5165/__test/\(route)"))
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertTrue((200..<300).contains(status), "Fixture returned \(status)")
        return data
    }

    private struct Counts: Decodable, Equatable {
        let answers: Int
        let reviewBatches: Int
        let takeovers: Int
        let releases: Int
        let sessionReads: Int
        let antiforgeryRequests: Int
        let antiforgeryRejections: Int
        let registrations: Int
    }
}
