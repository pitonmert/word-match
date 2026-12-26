using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using WordMatch.API.Data;
using WordMatch.API.Features.Words;

namespace WordMatch.API.Features.Study;

public sealed class StudyService(
    ApplicationDbContext db,
    StudyPlanner planner,
    StudyQuestionFactory questionFactory,
    TimeProvider timeProvider,
    IHttpContextAccessor httpContextAccessor,
    StudyDeviceIdentity devices
)
{
    private const string ServerDefaultDeviceId = "server-default-device";

    private const string SessionOwnedByAnotherDeviceCode = "study_session_owned_by_another_device";
    private const string SessionChangedCode = "study_session_changed";

    private bool WantsQuestionPackage =>
        httpContextAccessor.HttpContext?.Request.Query["questionPackage"].ToString() == "1";

    private bool WantsEndOfSessionRetry =>
        httpContextAccessor.HttpContext?.Request.Query["endOfSessionRetry"].ToString() == "1";

    private bool WantsWholeTopic =>
        WantsSeparateReview && httpContextAccessor.HttpContext?.Request.Query["wholeTopic"].ToString() == "1";

    private bool WantsSeparateReview =>
        WantsEndOfSessionRetry
        && httpContextAccessor.HttpContext?.Request.Query["separateReview"].ToString() == "1";

    private bool WantsQueuedReview =>
        WantsSeparateReview
        && httpContextAccessor.HttpContext?.Request.Query["reviewQueue"].ToString() == "1";

    private Guid ReadReviewBatchId()
    {
        if (Guid.TryParse(httpContextAccessor.HttpContext?.Request.Query["reviewBatchId"], out var id)
            && id != Guid.Empty)
            return id;

        throw new StudyValidationException("Pekiştirme kimliği gerekli.");
    }

    private bool WantsReviewContinuation =>
        WantsSeparateReview
        && httpContextAccessor.HttpContext?.Request.Query["nextMode"].ToString() == "Review";

    private string GetCurrentDeviceId() =>
        httpContextAccessor.HttpContext is { } context
            ? devices.GetOrCreateDeviceId(context)
            : ServerDefaultDeviceId;

    private static bool IsSessionAvailableToDevice(StudySession session, string deviceId) =>
        session.OwnerDeviceId == deviceId;

    public async Task<StudyOverviewResponse> GetOverviewAsync(
        string userId,
        CancellationToken cancellationToken
    )
    {
        var deviceId = GetCurrentDeviceId();
        var topics = await LoadCurriculumTopicsAsync(cancellationToken);
        var answeredDimensions = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
        var completedWordIds = GetCompletedWordIds(answeredDimensions);
        var recognitionWordIds = GetAnsweredWordIds(
            answeredDimensions,
            VocabularyMasteryDimension.WrittenRecognition
        );
        var now = timeProvider.GetUtcNow();
        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        var activeTopics = topics
            .Where(item => item.Status == CurriculumTopicStatus.Active)
            .ToList();
        var curriculumTopic = FindCurrentTopic(activeTopics, answeredDimensions);
        var plannableTopic = FindCurrentPlannableTopic(
            activeTopics,
            answeredDimensions,
            pausedDimensions
        );
        var canStartReview = WantsEndOfSessionRetry || HasCompletedTopic(activeTopics, completedWordIds);
        var activeSession = await db
            .StudySessions.AsNoTracking()
            .Include(item => item.CurriculumTopic)
                .ThenInclude(item => item!.Words)
            .AsSplitQuery()
            .SingleOrDefaultAsync(
                item => item.UserId == userId && item.Status == StudySessionStatus.Active,
                cancellationToken
            );
        var continuationReservation = activeSession is null
            ? await db
                .StudySessions.AsNoTracking()
                .Include(item => item.CurriculumTopic)
                    .ThenInclude(item => item!.Words)
                .AsSplitQuery()
                .Where(item =>
                    item.UserId == userId
                    && item.Status == StudySessionStatus.Completed
                    && item.ContinuationReservedAtUtc != null
                )
                .OrderByDescending(item => item.ContinuationReservedAtUtc)
                .FirstOrDefaultAsync(cancellationToken)
            : null;
        var activeHasAnswers = activeSession is not null && await HasAnswersAsync(activeSession.Id, cancellationToken);
        var suspended = await db.StudySessions.AsNoTracking()
            .Where(item => item.UserId == userId && item.Status == StudySessionStatus.Suspended
                && item.Questions.Any(question => question.Outcome != null))
            .Select(item => new { item.Mode, item.CurriculumTopicId })
            .ToListAsync(cancellationToken);
        var latestTopicId = await db.StudySessions.AsNoTracking()
            .Where(item => item.UserId == userId && item.Mode == StudySessionMode.Topic
                && item.Status != StudySessionStatus.Abandoned
                && item.Questions.Any(question => question.Outcome != null))
            .OrderByDescending(item => item.LastActivityAtUtc)
            .ThenByDescending(item => item.StartedAtUtc)
            .Select(item => item.CurriculumTopicId)
            .FirstOrDefaultAsync(cancellationToken);
        // Older iPhone builds use the home card as the active session target.
        var wantsAnsweredHome = httpContextAccessor.HttpContext?.Request.Query["answeredHome"].ToString() == "1";
        var prefersActiveTopic = activeSession?.Mode == StudySessionMode.Topic
            && (activeHasAnswers || !wantsAnsweredHome);
        var preferredTopicId = prefersActiveTopic ? activeSession!.CurriculumTopicId : latestTopicId;
        var homeTopic = activeTopics.FirstOrDefault(item => item.Id == preferredTopicId
            && (item.Words.Any(word => !completedWordIds.Contains(word.WordId))
                || suspended.Any(work => work.CurriculumTopicId == item.Id)
                || prefersActiveTopic && activeSession?.CurriculumTopicId == item.Id)) ?? curriculumTopic;

        var session = activeSession ?? continuationReservation;
        var isSessionAvailable =
            session is not null && IsSessionAvailableToDevice(session, deviceId);
        var nextActionTopic =
            session?.Status == StudySessionStatus.Active ? session.CurriculumTopic : plannableTopic;
        var pendingResults = continuationReservation is null
            ? null
            : new StudyPendingResultsResponse(
                continuationReservation.CurriculumTopic is { } completedTopic
                    ? ToTopicResponse(completedTopic, completedWordIds, recognitionWordIds)
                    : null
            );
        var nextAction =
            session is not null
                ? new StudyNextActionResponse(
                    isSessionAvailable
                        ? StudyNextActionKind.Resume
                        : StudyNextActionKind.Unavailable,
                    isSessionAvailable ? session.Id : null,
                    nextActionTopic is null
                        ? null
                        : ToTopicResponse(nextActionTopic, completedWordIds, recognitionWordIds),
                    pendingResults,
                    activeSession is null ? null : activeHasAnswers
                )
            : plannableTopic is null ? null
            : new StudyNextActionResponse(
                StudyNextActionKind.StartTopic,
                null,
                ToTopicResponse(plannableTopic, completedWordIds, recognitionWordIds)
            );

        return new StudyOverviewResponse(
            curriculumTopic is null
                ? null
                : ToTopicResponse(curriculumTopic, completedWordIds, recognitionWordIds),
            curriculumTopic is null,
            canStartReview
                ? await CountReviewQuestionsAsync(
                    userId,
                    topics,
                    answeredDimensions,
                    cancellationToken
                )
                : 0,
            nextAction,
            activeTopics
                .GroupBy(item => item.Level)
                .OrderBy(group => group.Key)
                .Select(group => new StudyLevelResponse(
                    group.Key,
                    group
                        .OrderBy(item => item.SortOrder)
                        .Select(item => ToTopicResponse(item, completedWordIds, recognitionWordIds))
                        .ToList()
                ))
                .ToList(),
            homeTopic is null ? null : ToTopicResponse(homeTopic, completedWordIds, recognitionWordIds),
            suspended.Where(item => item.CurriculumTopicId.HasValue)
                .Select(item => item.CurriculumTopicId!.Value).ToList(),
            !WantsQueuedReview && suspended.Any(item => item.Mode == StudySessionMode.Review)
        );
    }

    public async Task<StartStudySessionResult> StartOrResumeAsync(
        string userId,
        StartStudySessionRequest request,
        CancellationToken cancellationToken
    )
    {
        if (WantsSeparateReview || request.ReplaceActiveSession)
        {
            if (request.Mode == StudySessionMode.Review && request.CurriculumTopicId is not null)
                throw new StudyValidationException("Pekiştirme konu seçimi kabul etmez.");
            return await SwitchWorkAsync(userId, request.Mode, request.CurriculumTopicId, null, cancellationToken);
        }

        var deviceId = GetCurrentDeviceId();
        if (request.Mode == StudySessionMode.Review && request.CurriculumTopicId is not null)
            throw new StudyValidationException("Tekrar oturumu konu seçimi kabul etmez.");
        if (request.ReplaceActiveSession && request.CurriculumTopicId is null)
            throw new StudyValidationException(
                "Yalnızca seçilen bir konu mevcut çalışmanın yerine geçebilir."
            );

        if (request.Mode == StudySessionMode.Topic && request.CurriculumTopicId is null)
            return await ContinueAsync(userId, cancellationToken);

        var topics = await LoadCurriculumTopicsAsync(cancellationToken);
        var answeredDimensions = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
        var completedWordIds = GetCompletedWordIds(answeredDimensions);
        var canStartReview = WantsEndOfSessionRetry || HasCompletedTopic(topics, completedWordIds);
        var now = timeProvider.GetUtcNow();
        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        var targetTopic =
            request.Mode == StudySessionMode.Topic
                ? ResolveExplicitTopic(topics, request.CurriculumTopicId)
                : null;

        var activeSession = await db.StudySessions.SingleOrDefaultAsync(
            item => item.UserId == userId && item.Status == StudySessionStatus.Active,
            cancellationToken
        );
        await EnsureActiveSessionIsOwnedAsync(activeSession, deviceId, cancellationToken);
        if (activeSession is null)
            _ = await ReleaseOwnContinuationReservationAsync(userId, deviceId, cancellationToken);
        if (
            activeSession is not null
            && activeSession.Mode == request.Mode
            && activeSession.CurriculumTopicId == targetTopic?.Id
        )
        {
            return new StartStudySessionResult(
                false,
                await GetAsync(userId, activeSession.Id, cancellationToken)
            );
        }

        if (request.Mode == StudySessionMode.Review && !canStartReview)
            throw new StudyConflictException(
                "Tekrar oturumu açmadan önce bir konunun tüm kelimelerini tamamlayın."
            );

        if (
            request.Mode == StudySessionMode.Review
            && activeSession?.Mode == StudySessionMode.Topic
        )
            throw new StudyConflictException(
                "Mevcut konu oturumunu tamamlamadan tekrar oturumuna geçemezsiniz."
            );

        if (activeSession is not null && !request.ReplaceActiveSession)
            throw new StudyConflictException(
                "Devam eden çalışman var. Konuyu değiştirmek için onayla."
            );

        if (activeSession is not null)
        {
            activeSession.Status = StudySessionStatus.Abandoned;
            activeSession.LastActivityAtUtc = now;
        }

        var plan = await CreatePlanAsync(
            userId,
            request.Mode,
            targetTopic,
            topics,
            answeredDimensions,
            pausedDimensions,
            new HashSet<StudyQuestionKey>(),
            request.Mode == StudySessionMode.Review ? StudyPlanner.ReviewSessionSize : int.MaxValue,
            now,
            cancellationToken
        );
        if (plan.Count == 0)
            throw new StudyConflictException(
                request.Mode == StudySessionMode.Topic
                    ? targetTopic!.Words.Any(word =>
                        StudyPlanner.SupportedDimensions.Any(dimension =>
                            !answeredDimensions.Contains(
                                new StudyQuestionKey(word.WordId, dimension)
                            )
                        )
                    )
                        ? "Bu konuda şu an çalışılabilecek soru yok."
                        : "Bu konudaki tüm kelimeler tanıtıldı."
                    : "Şu anda tekrar edilecek kelime yok."
            );

        var session = new StudySession
        {
            UserId = userId,
            OwnerDeviceId = deviceId,
            Mode = request.Mode,
            CurriculumTopicId = targetTopic?.Id,
            StartedAtUtc = now,
            LastActivityAtUtc = now,
        };
        AppendQuestions(session, plan, await LoadAllWordsAsync(cancellationToken), 0);

        return await SaveNewSessionAsync(userId, deviceId, session, cancellationToken);
    }

    private Task<bool> HasAnswersAsync(Guid sessionId, CancellationToken cancellationToken) =>
        db.StudySessions.Where(item => item.Id == sessionId)
            .AnyAsync(item => item.Questions.Any(question => question.Outcome != null), cancellationToken);

    private async Task<StartStudySessionResult> SwitchWorkAsync(
        string userId,
        StudySessionMode mode,
        int? topicId,
        Guid? completedSessionId,
        CancellationToken cancellationToken
    )
    {
        var deviceId = GetCurrentDeviceId();
        var batchId = WantsQueuedReview && mode == StudySessionMode.Review ? ReadReviewBatchId() : (Guid?)null;
        Guid resultId;
        bool isCreated;
        await using (var transaction = await db.Database.BeginTransactionAsync(cancellationToken))
        {
            // Serialize switches, including the case where no active session exists yet.
            await db.Database.SqlQuery<int>(
                $"""SELECT 1 AS "Value" FROM "AspNetUsers" WHERE "Id" = {userId} FOR NO KEY UPDATE"""
            ).ToListAsync(cancellationToken);
            if (batchId is { } requestedId && await db.StudySessions.AsNoTracking()
                .AnyAsync(item => item.Id == requestedId && item.UserId == userId
                    && item.Mode == StudySessionMode.Review, cancellationToken))
            {
                await transaction.CommitAsync(cancellationToken);
                return new StartStudySessionResult(false, await GetAsync(userId, requestedId, cancellationToken));
            }

            var activeId = await db.StudySessions.AsNoTracking()
                .Where(item => item.UserId == userId && item.Status == StudySessionStatus.Active)
                .Select(item => (Guid?)item.Id).SingleOrDefaultAsync(cancellationToken);
            if (activeId is { } id)
                await LockSessionAsync(userId, id, cancellationToken);
            var active = await db.StudySessions.SingleOrDefaultAsync(
                item => item.UserId == userId && item.Status == StudySessionStatus.Active,
                cancellationToken);
            await EnsureActiveSessionIsOwnedAsync(active, deviceId, cancellationToken);

            if (completedSessionId is { } sourceId)
            {
                var source = await LoadContinuationReservationAsync(userId, sourceId, cancellationToken)
                    ?? throw new StudyNotFoundException();
                await EnsureContinuationReservationIsOwnedAsync(source, deviceId, cancellationToken);
                if (active is not null)
                    throw new StudyConflictException("Devam eden bir çalışma zaten açık.");
                topicId ??= mode == StudySessionMode.Topic
                    ? source.CurriculumTopicId ?? source.ReturnToCurriculumTopicId : null;
            }

            var topics = await LoadCurriculumTopicsAsync(cancellationToken);
            var answered = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
            var now = timeProvider.GetUtcNow();
            var deferred = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
            var suspended = await db.StudySessions
                .Where(item => item.UserId == userId && item.Status == StudySessionStatus.Suspended)
                .ToListAsync(cancellationToken);
            CurriculumTopic? target = null;
            if (mode == StudySessionMode.Topic)
            {
                var activeTopics = topics.Where(item => item.Status == CurriculumTopicStatus.Active).ToList();
                var explicitTopic = topicId is not null && completedSessionId is null;
                if (explicitTopic)
                {
                    target = ResolveExplicitTopic(activeTopics, topicId);
                }
                else
                {
                    if (topicId is null)
                    {
                        topicId = active?.Mode == StudySessionMode.Topic
                            && await HasAnswersAsync(active.Id, cancellationToken)
                            ? active.CurriculumTopicId
                            : await db.StudySessions.AsNoTracking()
                                .Where(item => item.UserId == userId && item.Mode == StudySessionMode.Topic
                                    && item.Status != StudySessionStatus.Abandoned
                                    && item.Questions.Any(question => question.Outcome != null))
                                .OrderByDescending(item => item.LastActivityAtUtc)
                                .ThenByDescending(item => item.StartedAtUtc)
                                .Select(item => item.CurriculumTopicId).FirstOrDefaultAsync(cancellationToken);
                    }
                    target = activeTopics.FirstOrDefault(item => item.Id == topicId);
                    if (target is null || !IsTopicPlannable(target, answered, deferred)
                        && active?.CurriculumTopicId != target.Id
                        && !suspended.Any(item => item.CurriculumTopicId == target.Id))
                    {
                        target = FindCurrentPlannableTopic(activeTopics, answered, deferred)
                            ?? activeTopics.FirstOrDefault(item =>
                                suspended.Any(work => work.CurriculumTopicId == item.Id));
                    }
                }
                if (target is null)
                    throw new StudyConflictException("Şu an çalışılabilecek konu yok.");
            }

            if (batchId is null && active is not null && active.Mode == mode && active.CurriculumTopicId == target?.Id)
            {
                resultId = active.Id;
                isCreated = false;
            }
            else
            {
                var saved = batchId is null
                    ? suspended.SingleOrDefault(item => item.Mode == mode && item.CurriculumTopicId == target?.Id)
                    : null;
                if (saved is null)
                {
                    var plan = await CreatePlanAsync(userId, mode, target, topics, answered, deferred,
                        new HashSet<StudyQuestionKey>(),
                        mode == StudySessionMode.Review ? StudyPlanner.ReviewSessionSize : int.MaxValue,
                        now, cancellationToken);
                    if (plan.Count == 0)
                        throw new StudyConflictException("Şu an çalışılabilecek soru yok.");
                    saved = new StudySession
                    {
                        Id = batchId ?? Guid.NewGuid(),
                        UserId = userId, OwnerDeviceId = deviceId, Mode = mode,
                        CurriculumTopicId = target?.Id, StartedAtUtc = now, LastActivityAtUtc = now,
                    };
                    AppendQuestions(saved, plan, await LoadAllWordsAsync(cancellationToken), 0);
                    if (WantsEndOfSessionRetry && batchId is null)
                        saved.FirstRoundQuestionCount = saved.Questions.Count;
                    isCreated = true;
                }
                else
                {
                    isCreated = false;
                }

                if (batchId is not null)
                {
                    foreach (var previous in suspended.Where(item => item.Mode == StudySessionMode.Review))
                        previous.Status = StudySessionStatus.Abandoned;
                }

                if (active is not null)
                {
                    active.Status = !(WantsQueuedReview && active.Mode == StudySessionMode.Review)
                        && await HasAnswersAsync(active.Id, cancellationToken)
                        ? StudySessionStatus.Suspended : StudySessionStatus.Abandoned;
                    active.LastActivityAtUtc = NextActivity(active.LastActivityAtUtc, now);
                    // Free the single-active index before promoting the saved session.
                    await db.SaveChangesAsync(cancellationToken);
                }
                else
                {
                    _ = await ReleaseOwnContinuationReservationAsync(userId, deviceId, cancellationToken);
                    if (batchId is not null)
                        await db.SaveChangesAsync(cancellationToken);
                }

                if (isCreated)
                    db.StudySessions.Add(saved);
                else
                {
                    saved.Status = StudySessionStatus.Active;
                    saved.OwnerDeviceId = deviceId;
                    saved.LastActivityAtUtc = NextActivity(saved.LastActivityAtUtc, now);
                }
                resultId = saved.Id;
                await db.SaveChangesAsync(cancellationToken);
            }
            await transaction.CommitAsync(cancellationToken);
        }
        db.ChangeTracker.Clear();
        return new StartStudySessionResult(isCreated, await GetAsync(userId, resultId, cancellationToken));
    }

    public async Task<StartStudySessionResult> ContinueAsync(
        string userId,
        CancellationToken cancellationToken
    )
    {
        if (WantsSeparateReview)
            return await SwitchWorkAsync(userId, StudySessionMode.Topic, null, null, cancellationToken);

        var deviceId = GetCurrentDeviceId();
        var activeSession = await db.StudySessions.SingleOrDefaultAsync(
            item => item.UserId == userId && item.Status == StudySessionStatus.Active,
            cancellationToken
        );
        await EnsureActiveSessionIsOwnedAsync(activeSession, deviceId, cancellationToken);
        if (activeSession is not null && (WantsEndOfSessionRetry || activeSession.Mode == StudySessionMode.Topic))
        {
            return new StartStudySessionResult(
                false,
                await GetAsync(userId, activeSession.Id, cancellationToken)
            );
        }

        var continuationReservation = activeSession is null
            ? await ReleaseOwnContinuationReservationAsync(userId, deviceId, cancellationToken)
            : null;
        if (continuationReservation is not null)
            continuationReservation.ContinuationReservedAtUtc = null;

        return await StartTopicContinuationAsync(
            userId,
            null,
            activeSession,
            cancellationToken,
            deviceId,
            continuationReservation
        );
    }

    public async Task<StartStudySessionResult> ContinueAfterCompletionAsync(
        string userId,
        Guid sessionId,
        CancellationToken cancellationToken
    )
    {
        if (WantsSeparateReview)
            return await SwitchWorkAsync(userId, WantsReviewContinuation ? StudySessionMode.Review : StudySessionMode.Topic,
                null, sessionId, cancellationToken);

        var deviceId = GetCurrentDeviceId();
        var sourceSession = await LoadContinuationReservationAsync(
            userId,
            sessionId,
            cancellationToken
        );
        if (sourceSession is null)
            throw new StudyNotFoundException();
        await EnsureContinuationReservationIsOwnedAsync(sourceSession, deviceId, cancellationToken);

        return await ContinueCompletedSessionAsync(
            userId,
            sourceSession,
            cancellationToken,
            deviceId
        );
    }

    public async Task<StudySessionResponse> TakeOverAsync(
        string userId,
        CancellationToken cancellationToken
    )
    {
        var deviceId = GetCurrentDeviceId();
        var session =
            await db
                .StudySessions.AsNoTracking()
                .Where(item =>
                    item.UserId == userId
                    && (
                        item.Status == StudySessionStatus.Active
                        || (
                            item.Status == StudySessionStatus.Completed
                            && item.ContinuationReservedAtUtc != null
                        )
                    )
                )
                .OrderByDescending(item => item.Status == StudySessionStatus.Active)
                .ThenByDescending(item => item.LastActivityAtUtc)
                .FirstOrDefaultAsync(cancellationToken)
            ?? throw new StudyNotFoundException();

        if (session.OwnerDeviceId != deviceId)
        {
            var activity = NextActivity(session.LastActivityAtUtc, timeProvider.GetUtcNow());
            var claimed = await db
                .StudySessions.Where(item =>
                    item.Id == session.Id
                    && item.UserId == userId
                    && item.OwnerDeviceId == session.OwnerDeviceId
                    && item.LastActivityAtUtc == session.LastActivityAtUtc
                    && (
                        item.Status == StudySessionStatus.Active
                        || (
                            item.Status == StudySessionStatus.Completed
                            && item.ContinuationReservedAtUtc != null
                        )
                    )
                )
                .ExecuteUpdateAsync(
                    setters =>
                        setters
                            .SetProperty(item => item.OwnerDeviceId, deviceId)
                            .SetProperty(item => item.LastActivityAtUtc, activity),
                    cancellationToken
                );
            if (claimed == 0)
                throw new StudyConflictException("Çalışma durumu değişti. Lütfen tekrar deneyin.");
        }

        return await GetAsync(userId, session.Id, cancellationToken);
    }

    private async Task<StartStudySessionResult> ContinueCompletedSessionAsync(
        string userId,
        StudySession sourceSession,
        CancellationToken cancellationToken,
        string deviceId
    )
    {
        if (sourceSession.Status != StudySessionStatus.Completed)
            throw new StudyConflictException("Önce mevcut çalışmayı tamamlayın.");

        var activeSessionExists = await db
            .StudySessions.AsNoTracking()
            .AnyAsync(
                item => item.UserId == userId && item.Status == StudySessionStatus.Active,
                cancellationToken
            );
        if (activeSessionExists)
            throw new StudyConflictException("Devam eden bir çalışma zaten açık.");

        var returnTopicId =
            sourceSession.Mode == StudySessionMode.Topic
                ? sourceSession.CurriculumTopicId
                : sourceSession.ReturnToCurriculumTopicId;
        if (WantsEndOfSessionRetry && !WantsReviewContinuation)
            return await StartTopicContinuationAsync(
                userId, returnTopicId, null, cancellationToken, deviceId, sourceSession,
                allowReviewFallback: !WantsSeparateReview
            );

        var topics = await LoadCurriculumTopicsAsync(cancellationToken);
        var answeredDimensions = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
        var now = timeProvider.GetUtcNow();
        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        var reviewPlan = await CreatePlanAsync(
            userId,
            StudySessionMode.Review,
            null,
            topics,
            answeredDimensions,
            pausedDimensions,
            new HashSet<StudyQuestionKey>(),
            StudyPlanner.ReviewSessionSize,
            now,
            cancellationToken
        );
        if (reviewPlan.Count > 0)
        {
            var reviewSession = new StudySession
            {
                UserId = userId,
                OwnerDeviceId = deviceId,
                Mode = StudySessionMode.Review,
                ReturnToCurriculumTopicId = returnTopicId,
                StartedAtUtc = now,
                LastActivityAtUtc = now,
            };
            AppendQuestions(
                reviewSession,
                reviewPlan,
                await LoadAllWordsAsync(cancellationToken),
                0
            );

            sourceSession.ContinuationReservedAtUtc = null;

            return await SaveNewSessionAsync(userId, deviceId, reviewSession, cancellationToken);
        }

        if (WantsReviewContinuation)
            throw new StudyConflictException("Şu an pekiştirilecek soru yok.");

        return await StartTopicContinuationAsync(
            userId,
            returnTopicId,
            null,
            cancellationToken,
            deviceId,
            sourceSession
        );
    }

    private async Task<StartStudySessionResult> StartTopicContinuationAsync(
        string userId,
        int? preferredTopicId,
        StudySession? sessionToAbandon,
        CancellationToken cancellationToken,
        string deviceId,
        StudySession? continuationReservation = null,
        bool allowReviewFallback = true
    )
    {
        var topics = await LoadCurriculumTopicsAsync(cancellationToken);
        var answeredDimensions = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
        var now = timeProvider.GetUtcNow();
        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        var preferredTopic = preferredTopicId is null
            ? null
            : topics.SingleOrDefault(item =>
                item.Id == preferredTopicId && item.Status == CurriculumTopicStatus.Active
            );
        var targetTopic =
            preferredTopic is not null
            && IsTopicPlannable(preferredTopic, answeredDimensions, pausedDimensions)
                ? preferredTopic
                : WantsEndOfSessionRetry
                    ? FindCurrentPlannableTopic(
                        topics.Where(item => item.Status == CurriculumTopicStatus.Active).ToList(),
                        answeredDimensions,
                        pausedDimensions
                    )
                    : ResolveNextPlannableTopic(topics, answeredDimensions, pausedDimensions);
        if (targetTopic is null && !allowReviewFallback)
            throw new StudyConflictException("Şu an çalışılabilecek konu yok.");
        var mode = targetTopic is null ? StudySessionMode.Review : StudySessionMode.Topic;
        var plan = await CreatePlanAsync(
            userId,
            mode,
            targetTopic,
            topics,
            answeredDimensions,
            pausedDimensions,
            new HashSet<StudyQuestionKey>(),
            int.MaxValue,
            now,
            cancellationToken
        );
        if (plan.Count == 0)
            throw new StudyConflictException("Şu an çalışılabilecek soru yok.");

        if (sessionToAbandon is not null)
        {
            sessionToAbandon.Status = StudySessionStatus.Abandoned;
            sessionToAbandon.LastActivityAtUtc = now;
        }
        if (continuationReservation is not null)
            continuationReservation.ContinuationReservedAtUtc = null;

        var session = new StudySession
        {
            UserId = userId,
            OwnerDeviceId = deviceId,
            Mode = mode,
            CurriculumTopicId = targetTopic?.Id,
            ReturnToCurriculumTopicId = mode == StudySessionMode.Review ? preferredTopicId : null,
            StartedAtUtc = now,
            LastActivityAtUtc = now,
        };
        AppendQuestions(session, plan, await LoadAllWordsAsync(cancellationToken), 0);

        return await SaveNewSessionAsync(userId, deviceId, session, cancellationToken);
    }

    public async Task<StudySessionResponse> GetAsync(
        string userId,
        Guid sessionId,
        CancellationToken cancellationToken
    )
    {
        // The package and its revision must describe the same version of the session.
        await using var transaction = WantsQuestionPackage
            ? await db.Database.BeginTransactionAsync(cancellationToken)
            : null;
        if (transaction is not null)
            await LockSessionAsync(userId, sessionId, cancellationToken);
        var session = await LoadSessionAsync(
            userId,
            sessionId,
            GetCurrentDeviceId(),
            cancellationToken
        );
        if (session.Status == StudySessionStatus.Abandoned)
            throw new StudyNotFoundException();
        if (session.Status == StudySessionStatus.Suspended)
            throw new StudyConflictException("Çalışma başka bir konuya geçildiği için bekliyor.", SessionChangedCode);

        var response = await ToResponseAsync(userId, session, cancellationToken);
        if (transaction is not null)
            await transaction.CommitAsync(cancellationToken);
        return response;
    }

    public async Task<StudyAnswerResponse> AnswerAsync(
        string userId,
        Guid sessionId,
        AnswerStudyQuestionRequest request,
        CancellationToken cancellationToken
    )
    {
        if (request.SelectedIndex is not null && request.WrittenAnswer is not null)
            throw new StudyValidationException("Yalnızca bir cevap türü gönderin.");

        var deviceId = GetCurrentDeviceId();
        var usesRevision = request.ExpectedRevision is not null;
        var normalizedAnswer = request.WrittenAnswer is null
            ? null
            : QuestionFactory.NormalizeAnswer(request.WrittenAnswer);
        await using var transaction = await db.Database.BeginTransactionAsync(cancellationToken);
        await LockSessionAsync(userId, sessionId, cancellationToken);
        var session = await LoadSessionAsync(
            userId,
            sessionId,
            deviceId,
            cancellationToken,
            usesRevision
        );

        if (usesRevision && request.ExpectedRevision != Revision(session))
        {
            // A lost response may be retried only while this is still the last committed answer.
            var previous = session.Questions.SingleOrDefault(item =>
                item.Position == request.Position
            );
            if (
                session.Status != StudySessionStatus.Abandoned
                && previous is not null
                && previous.WordId == request.WordId
                && previous.Outcome is not null
                && previous.AnsweredAtUtc == session.LastActivityAtUtc
                && previous.SelectedIndex == request.SelectedIndex
                && previous.SelectedText == normalizedAnswer
            )
            {
                var replay = await ToAnswerResponseAsync(
                    userId,
                    session,
                    previous,
                    true,
                    cancellationToken
                );
                await transaction.CommitAsync(cancellationToken);
                return replay;
            }

            throw new StudyConflictException(
                "Çalışma başka bir yerde güncellendi.",
                SessionChangedCode
            );
        }

        if (session.Status != StudySessionStatus.Active)
            throw new StudyConflictException("Bu Study oturumu etkin değil.", SessionChangedCode);

        var question = session
            .Questions.OrderBy(item => item.GroupIndex).ThenBy(item => item.Position)
            .FirstOrDefault(item => item.Outcome is null);
        if (
            question is null
            || question.Position != request.Position
            || question.WordId != request.WordId
        )
            throw new StudyConflictException("Bu soru artık etkin değil.", SessionChangedCode);

        var outcome = DetermineOutcome(question, request.SelectedIndex, normalizedAnswer);
        var now = timeProvider.GetUtcNow();
        var activity = NextActivity(session.LastActivityAtUtc, now);
        question.Outcome = outcome;
        question.SelectedIndex = request.SelectedIndex;
        question.SelectedText = normalizedAnswer;
        question.AnsweredAtUtc = activity;

        if (!question.IsRetry)
        {
            if (
                session.FirstRoundQuestionCount is not null
                && question.IsIntroduction
                && outcome != StudyOutcome.Correct
            )
                await EnsureIntroductionAsync(userId, question.WordId, now, cancellationToken);
            else
                await RecordProgressAsync(userId, question, outcome, now, cancellationToken);
        }
        else if (outcome == StudyOutcome.Correct)
        {
            var original = session.Questions.FirstOrDefault(item =>
                !item.IsRetry && item.WordId == question.WordId
                && item.Dimension == question.Dimension && item.IsIntroduction);
            if (
                original is not null
                && !await db.UserWordMastery.AnyAsync(
                    item => item.UserId == userId && item.WordId == question.WordId
                        && item.Dimension == question.Dimension,
                    cancellationToken
                )
            )
            {
                // Keep the initial outcome for scheduling after the learner repairs the answer.
                await RecordProgressAsync(userId, original, original.Outcome!.Value, now, cancellationToken);
            }
        }

        if (session.FirstRoundQuestionCount is not null && outcome != StudyOutcome.Correct)
        {
            db.StudySessionQuestions.Add(new StudySessionQuestion
            {
                StudySession = session,
                Position = session.Questions.Max(item => item.Position) + 1,
                WordId = question.WordId,
                Dimension = question.Dimension,
                Kind = question.Kind,
                EnglishSnapshot = question.EnglishSnapshot,
                PromptSnapshot = question.PromptSnapshot,
                CorrectAnswerSnapshot = question.CorrectAnswerSnapshot,
                Options = question.Options,
                CorrectIndex = question.CorrectIndex,
                AcceptedAnswersSnapshot = question.AcceptedAnswersSnapshot,
                IsRetry = true,
                GroupIndex = question.GroupIndex,
                IsIntroduction = question.IsIntroduction,
            });
        }

        session.LastActivityAtUtc = activity;
        if (session.Questions.All(item => item.Outcome is not null))
        {
            session.Status = StudySessionStatus.Completed;
            session.CompletedAtUtc = now;
            session.ContinuationReservedAtUtc = now;
        }

        await db.SaveChangesAsync(cancellationToken);
        var response = await ToAnswerResponseAsync(
            userId,
            session,
            question,
            usesRevision,
            cancellationToken
        );
        await transaction.CommitAsync(cancellationToken);
        return response;
    }

    private async Task RecordProgressAsync(
        string userId,
        StudySessionQuestion question,
        StudyOutcome outcome,
        DateTimeOffset now,
        CancellationToken cancellationToken
    )
    {
        var existingMastery = await db.UserWordMastery.SingleOrDefaultAsync(
            item =>
                item.UserId == userId
                && item.WordId == question.WordId
                && item.Dimension == question.Dimension,
            cancellationToken
        );
        if (existingMastery is null)
        {
            existingMastery = new UserWordMastery
            {
                UserId = userId,
                WordId = question.WordId,
                Dimension = question.Dimension,
            };
            db.UserWordMastery.Add(existingMastery);
        }

        await EnsureIntroductionAsync(userId, question.WordId, now, cancellationToken);
        MasteryScheduler.Apply(existingMastery, outcome, now);
    }

    private async Task EnsureIntroductionAsync(
        string userId, int wordId, DateTimeOffset now, CancellationToken cancellationToken)
    {
        if (!await db.UserWordIntroductions.AnyAsync(
                item => item.UserId == userId && item.WordId == wordId, cancellationToken))
            db.UserWordIntroductions.Add(new UserWordIntroduction
            {
                UserId = userId,
                WordId = wordId,
                IntroducedAtUtc = now,
            });
    }

    public async Task ReportQuestionAsync(
        string userId,
        Guid sessionId,
        ReportStudyQuestionRequest request,
        CancellationToken cancellationToken
    )
    {
        if (request.Position < 0 || request.WordId <= 0 ||
            request.Draft?.Length > 4000 || request.WrittenAnswer?.Length > 4000 ||
            request.CapturedAtUtc == default)
            throw new StudyValidationException("Soru bildirimi geçersiz.");

        var session = await db.StudySessions.AsNoTracking()
            .Include(item => item.CurriculumTopic)
            .SingleOrDefaultAsync(item => item.Id == sessionId && item.UserId == userId, cancellationToken)
            ?? throw new StudyNotFoundException();
        var existing = await db.StudyQuestionReports.AsNoTracking().AnyAsync(
            item => item.StudySessionId == sessionId && item.Position == request.Position,
            cancellationToken
        );
        if (existing)
            return;

        var question = await db.StudySessionQuestions.AsNoTracking()
            .Include(item => item.Word)
            .SingleOrDefaultAsync(item => item.StudySessionId == sessionId &&
                item.Position == request.Position && item.WordId == request.WordId, cancellationToken);
        if (question is null || (request.Outcome is not null && question.Outcome is null))
            throw new StudyConflictException("Soru henüz eşitlenmedi.", "study_report_waiting_for_question");
        if (request.SelectedIndex is int index &&
            (question.Options is null || index < 0 || index >= question.Options.Length))
            throw new StudyValidationException("Soru bildirimi geçersiz.");

        var now = timeProvider.GetUtcNow();
        var snapshot = JsonSerializer.Serialize(new
        {
            session.Mode,
            SessionTopic = session.CurriculumTopic is null ? null : new
            {
                session.CurriculumTopic.Level,
                session.CurriculumTopic.Topic,
            },
            question.Dimension,
            question.Kind,
            question.EnglishSnapshot,
            question.PromptSnapshot,
            question.CorrectAnswerSnapshot,
            question.Options,
            question.CorrectIndex,
            question.AcceptedAnswersSnapshot,
            question.IsRetry,
            question.IsIntroduction,
            SourceWord = new
            {
                question.Word.ImportKey,
                question.Word.English,
                question.Word.TurkishTranslations,
                question.Word.PartOfSpeech,
                question.Word.Level,
                question.Word.Topic,
            },
            ReportedAnswer = new
            {
                request.Draft,
                request.WrittenAnswer,
                request.SelectedIndex,
                SelectedOption = request.SelectedIndex is int selected ? question.Options![selected] : null,
                request.Outcome,
            },
            ServerAnswer = new { question.SelectedIndex, question.SelectedText, question.Outcome, question.AnsweredAtUtc },
        }, ReportJsonOptions);

        // The same attempt can be marked on two devices or resent after a lost response.
        await db.Database.ExecuteSqlInterpolatedAsync($"""
            INSERT INTO "StudyQuestionReports"
              ("Id", "UserId", "StudySessionId", "Position", "WordId", "ImportKey", "Snapshot", "CapturedAtUtc", "ReceivedAtUtc")
            VALUES ({Guid.NewGuid()}, {userId}, {sessionId}, {request.Position}, {request.WordId},
              {question.Word.ImportKey}, CAST({snapshot} AS jsonb), {request.CapturedAtUtc.ToUniversalTime()}, {now})
            ON CONFLICT ("StudySessionId", "Position") DO NOTHING
            """, cancellationToken);
    }

    private static readonly JsonSerializerOptions ReportJsonOptions = new(JsonSerializerDefaults.Web)
    {
        Converters = { new JsonStringEnumConverter() },
    };

    private async Task<StudyAnswerResponse> ToAnswerResponseAsync(
        string userId,
        StudySession session,
        StudySessionQuestion question,
        bool usesRevision,
        CancellationToken cancellationToken
    )
    {
        var response = await ToResponseAsync(userId, session, cancellationToken, usesRevision);
        return new StudyAnswerResponse(
            question.Outcome!.Value,
            question.CorrectIndex,
            question.SelectedIndex,
            question.SelectedText,
            question.CorrectAnswerSnapshot,
            session.Status == StudySessionStatus.Completed,
            response
        );
    }

    public async Task<StudySessionResponse> DeferSkillAsync(
        string userId,
        Guid sessionId,
        DeferStudySkillRequest request,
        CancellationToken cancellationToken
    )
    {
        if (!StudyPlanner.SupportedDimensions.Contains(request.Dimension))
            throw new StudyValidationException("Bu soru türü ertelenemez.");

        await using var transaction = await db.Database.BeginTransactionAsync(cancellationToken);
        await LockSessionAsync(userId, sessionId, cancellationToken);
        var session = await LoadSessionAsync(
            userId,
            sessionId,
            GetCurrentDeviceId(),
            cancellationToken
        );
        if (session.Status != StudySessionStatus.Active)
            throw new StudyConflictException("Bu Study oturumu etkin değil.");
        if (session.FirstRoundQuestionCount is not null || (WantsQueuedReview && session.Mode == StudySessionMode.Review))
            throw new StudyConflictException("Daha sonra kaldığın yerden devam etmek için oturumu kapat.");

        var now = timeProvider.GetUtcNow();
        var pause = await db.UserStudySkillPauses.SingleOrDefaultAsync(
            item => item.UserId == userId && item.Dimension == request.Dimension,
            cancellationToken
        );
        if (pause is null)
        {
            db.UserStudySkillPauses.Add(
                new UserStudySkillPause
                {
                    UserId = userId,
                    Dimension = request.Dimension,
                    DeferredUntilUtc = now.AddMinutes(10),
                }
            );
        }
        else
        {
            pause.DeferredUntilUtc = now.AddMinutes(10);
        }

        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        pausedDimensions.Add(request.Dimension);
        _ = StudyPlanner.ResolveAllowedDimensions(pausedDimensions);
        var pending = session.Questions.Where(item => item.Outcome is null).ToList();

        session.LastActivityAtUtc = NextActivity(session.LastActivityAtUtc, now);
        db.StudySessionQuestions.RemoveRange(pending);
        session.Status = StudySessionStatus.Completed;
        session.CompletedAtUtc = now;
        session.ContinuationReservedAtUtc = now;

        await db.SaveChangesAsync(cancellationToken);
        await transaction.CommitAsync(cancellationToken);
        db.ChangeTracker.Clear();

        return await ToResponseAsync(
            userId,
            await LoadSessionAsync(userId, sessionId, GetCurrentDeviceId(), cancellationToken),
            cancellationToken
        );
    }

    public async Task AbandonAsync(
        string userId,
        Guid sessionId,
        CancellationToken cancellationToken
    )
    {
        var deviceId = GetCurrentDeviceId();
        var session =
            await db
                .StudySessions.AsNoTracking()
                .SingleOrDefaultAsync(
                    item => item.Id == sessionId && item.UserId == userId,
                    cancellationToken
                )
            ?? throw new StudyNotFoundException();

        if (session.OwnerDeviceId != deviceId)
            throw new StudyNotFoundException();

        if (
            session.Status == StudySessionStatus.Completed
            && session.ContinuationReservedAtUtc is not null
        )
        {
            await db
                .StudySessions.Where(item =>
                    item.Id == sessionId
                    && item.UserId == userId
                    && item.OwnerDeviceId == deviceId
                    && item.Status == StudySessionStatus.Completed
                )
                .ExecuteUpdateAsync(
                    setters =>
                        setters.SetProperty(
                            item => item.ContinuationReservedAtUtc,
                            (DateTimeOffset?)null
                        ),
                    cancellationToken
                );
            return;
        }

        if (session.Status != StudySessionStatus.Active)
            return;

        await db
            .StudySessions.Where(item =>
                item.Id == sessionId
                && item.UserId == userId
                && item.OwnerDeviceId == deviceId
                && item.Status == StudySessionStatus.Active
            )
            .ExecuteUpdateAsync(
                setters =>
                    setters
                        .SetProperty(item => item.Status, StudySessionStatus.Abandoned)
                        .SetProperty(item => item.LastActivityAtUtc, timeProvider.GetUtcNow()),
                cancellationToken
            );
    }

    private async Task<IReadOnlyList<PlannedStudyQuestion>> CreatePlanAsync(
        string userId,
        StudySessionMode mode,
        CurriculumTopic? topic,
        IReadOnlyList<CurriculumTopic> topics,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> deferredDimensions,
        IReadOnlySet<StudyQuestionKey> excludedQuestions,
        int limit,
        DateTimeOffset now,
        CancellationToken cancellationToken
    )
    {
        if (limit <= 0)
            return [];

        IReadOnlyList<PlannedStudyQuestion> plan;
        if (mode == StudySessionMode.Topic)
        {
            var topicWords = (topic?.Words ?? [])
                .Select(item => new CurriculumWordCandidate(
                    item.Word,
                    topic!.SortOrder,
                    item.LearningGroupSortOrder,
                    item.SortOrder
                ))
                .ToList();
            plan = planner.CreateTopicPlan(
                topicWords,
                answeredDimensions,
                deferredDimensions,
                excludedQuestions,
                WantsEndOfSessionRetry ? StudyPlanner.TopicSessionWordLimit : int.MaxValue,
                WantsWholeTopic
            );
            if (WantsEndOfSessionRetry && !WantsSeparateReview && plan.Count > 0)
            {
                var learningWordIds = plan.Select(item => item.Word.Id).ToHashSet();
                var review = await LoadReviewPlanAsync(
                    userId, answeredDimensions, deferredDimensions, excludedQuestions,
                    now, StudyPlanner.TopicSessionReviewLimit, learningWordIds, cancellationToken
                );
                plan = [.. plan, .. review];
            }
        }
        else
        {
            plan = await LoadReviewPlanAsync(
                userId, answeredDimensions, deferredDimensions, excludedQuestions,
                now, StudyPlanner.ReviewSessionSize, [], cancellationToken
            );
        }

        return plan.Count <= limit ? plan : plan.Take(limit).ToList();
    }

    private async Task<IReadOnlyList<PlannedStudyQuestion>> LoadReviewPlanAsync(
        string userId,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> deferredDimensions,
        IReadOnlySet<StudyQuestionKey> excludedQuestions,
        DateTimeOffset now,
        int limit,
        HashSet<int> learningWordIds,
        CancellationToken cancellationToken
    )
    {
        var masteries = await db.UserWordMastery.AsNoTracking()
            .Include(item => item.Word)
            .Where(item => item.UserId == userId && item.NextReviewAtUtc <= now)
            .ToListAsync(cancellationToken);
        if (WantsEndOfSessionRetry)
        {
            var completedWords = GetCompletedWordIds(answeredDimensions);
            masteries = masteries.Where(item =>
                completedWords.Contains(item.WordId) && !learningWordIds.Contains(item.WordId)
            ).ToList();
        }

        return planner.CreateReviewPlan(masteries, deferredDimensions, excludedQuestions, now, limit, WantsWholeTopic);
    }

    private void AppendQuestions(
        StudySession session,
        IReadOnlyList<PlannedStudyQuestion> plan,
        IReadOnlyList<Word> allWords,
        int startPosition
    )
    {
        for (var index = 0; index < plan.Count; index++)
        {
            var planned = plan[index];
            var snapshot = questionFactory.Create(planned.Word, planned.Dimension, allWords);
            session.Questions.Add(
                new StudySessionQuestion
                {
                    Position = startPosition + index,
                    WordId = planned.Word.Id,
                    Dimension = planned.Dimension,
                    Kind = snapshot.Kind,
                    EnglishSnapshot = planned.Word.English,
                    PromptSnapshot = snapshot.Prompt,
                    CorrectAnswerSnapshot = snapshot.CorrectAnswer,
                    Options = snapshot.Options,
                    CorrectIndex = snapshot.CorrectIndex,
                    AcceptedAnswersSnapshot = snapshot.AcceptedAnswers,
                    IsIntroduction = planned.IsIntroduction,
                    GroupIndex = planned.GroupIndex,
                }
            );
        }
    }

    private static CurriculumTopic ResolveExplicitTopic(
        IReadOnlyList<CurriculumTopic> topics,
        int? curriculumTopicId
    )
    {
        var activeTopics = topics
            .Where(item => item.Status == CurriculumTopicStatus.Active)
            .ToList();
        if (curriculumTopicId is not int id)
            throw new StudyValidationException("Konu seçimi gerekli.");

        return activeTopics.SingleOrDefault(item => item.Id == id)
            ?? throw new StudyNotFoundException();
    }

    private static CurriculumTopic ResolveNextPlannableTopic(
        IReadOnlyList<CurriculumTopic> topics,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> pausedDimensions
    )
    {
        var activeTopics = topics
            .Where(item => item.Status == CurriculumTopicStatus.Active)
            .ToList();
        return FindCurrentPlannableTopic(activeTopics, answeredDimensions, pausedDimensions)
            ?? throw new StudyConflictException(
                FindCurrentTopic(activeTopics, answeredDimensions) is null
                    ? "Curriculum'daki tüm konular tamamlandı."
                    : "Şu an çalışılabilecek soru yok. Ertelenen soru türü yeniden açıldığında devam edebilirsin."
            );
    }

    private static CurriculumTopic? FindCurrentTopic(
        IReadOnlyList<CurriculumTopic> activeTopics,
        IReadOnlySet<StudyQuestionKey> answeredDimensions
    ) =>
        activeTopics
            .OrderBy(item => item.Level)
            .ThenBy(item => item.SortOrder)
            .FirstOrDefault(item =>
                item.Words.Any(word =>
                    StudyPlanner.SupportedDimensions.Any(dimension =>
                        !answeredDimensions.Contains(new StudyQuestionKey(word.WordId, dimension))
                    )
                )
            );

    private static CurriculumTopic? FindCurrentPlannableTopic(
        IReadOnlyList<CurriculumTopic> activeTopics,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> pausedDimensions
    ) =>
        activeTopics
            .OrderBy(item => item.Level)
            .ThenBy(item => item.SortOrder)
            .FirstOrDefault(item => IsTopicPlannable(item, answeredDimensions, pausedDimensions));

    private static bool IsTopicPlannable(
        CurriculumTopic topic,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> pausedDimensions
    ) =>
        topic.Words.Any(word =>
            StudyPlanner.SupportedDimensions.Any(dimension =>
                !pausedDimensions.Contains(dimension)
                && !answeredDimensions.Contains(new StudyQuestionKey(word.WordId, dimension))
            )
        );

    private static bool HasCompletedTopic(
        IReadOnlyList<CurriculumTopic> topics,
        IReadOnlySet<int> completedWordIds
    ) =>
        topics.Any(topic =>
            topic.Status == CurriculumTopicStatus.Active
            && topic.Words.Count > 0
            && topic.Words.All(word => completedWordIds.Contains(word.WordId))
        );

    private static StudyTopicResponse ToTopicResponse(
        CurriculumTopic topic,
        IReadOnlySet<int> completedWordIds,
        IReadOnlySet<int> recognitionWordIds
    )
    {
        var introduced = topic.Words.Count(item => completedWordIds.Contains(item.WordId));
        var recognition = topic.Words.Count(item => recognitionWordIds.Contains(item.WordId));
        return new StudyTopicResponse(
            topic.Id,
            topic.Level,
            topic.Topic,
            introduced,
            recognition,
            topic.Words.Count,
            topic.Words.Count > 0 && introduced == topic.Words.Count
        );
    }

    private StudyOutcome DetermineOutcome(
        StudySessionQuestion question,
        int? selectedIndex,
        string? normalizedAnswer
    )
    {
        if (question.Kind == StudyQuestionKind.MultipleChoice)
        {
            if (normalizedAnswer is not null)
                throw new StudyValidationException("Bu soru için bir seçenek seçilmelidir.");
            if (selectedIndex is < 0 || selectedIndex >= question.Options!.Length)
                throw new StudyValidationException("Seçilen seçenek geçerli aralığın dışında.");

            return selectedIndex is null ? StudyOutcome.Review
                : selectedIndex == question.CorrectIndex ? StudyOutcome.Correct
                : StudyOutcome.Wrong;
        }

        if (selectedIndex is not null)
            throw new StudyValidationException("Bu soru yazılı cevap gerektiriyor.");
        if (normalizedAnswer is not null && normalizedAnswer.Length == 0)
            throw new StudyValidationException("Yazılı cevap boş olamaz.");

        return normalizedAnswer is null ? StudyOutcome.Review
            : questionFactory.IsWrittenAnswerCorrect(
                normalizedAnswer,
                question.AcceptedAnswersSnapshot
                    ?? throw new InvalidOperationException("Written Study question has no answers.")
            )
                ? StudyOutcome.Correct
            : StudyOutcome.Wrong;
    }

    private async Task<IReadOnlyList<CurriculumTopic>> LoadCurriculumTopicsAsync(
        CancellationToken cancellationToken
    )
    {
        var topics = await db
            .CurriculumTopics.AsNoTracking()
            .Include(item => item.Words)
                .ThenInclude(item => item.Word)
            .ToListAsync(cancellationToken);
        if (topics.Count == 0)
            throw new StudyConflictException(
                "Study curriculum'u henüz yüklenmemiş. Önce curriculum bootstrap çalıştırılmalıdır."
            );

        return topics;
    }

    private async Task<IReadOnlyList<Word>> LoadAllWordsAsync(
        CancellationToken cancellationToken
    ) => await db.Words.AsNoTracking().OrderBy(item => item.Id).ToListAsync(cancellationToken);

    private async Task<HashSet<StudyQuestionKey>> LoadAnsweredDimensionsAsync(
        string userId,
        CancellationToken cancellationToken
    ) =>
        await db
            .UserWordMastery.AsNoTracking()
            .Where(item => item.UserId == userId)
            .Where(item => StudyPlanner.SupportedDimensions.Contains(item.Dimension))
            .Select(item => new StudyQuestionKey(item.WordId, item.Dimension))
            .ToHashSetAsync(cancellationToken);

    private static HashSet<int> GetCompletedWordIds(
        IReadOnlySet<StudyQuestionKey> answeredDimensions
    ) =>
        answeredDimensions
            .Select(item => item.WordId)
            .Where(wordId =>
                StudyPlanner.SupportedDimensions.All(dimension =>
                    answeredDimensions.Contains(new StudyQuestionKey(wordId, dimension))
                )
            )
            .ToHashSet();

    private static HashSet<int> GetAnsweredWordIds(
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        VocabularyMasteryDimension dimension
    ) =>
        answeredDimensions
            .Where(item => item.Dimension == dimension)
            .Select(item => item.WordId)
            .ToHashSet();

    private async Task<int> CountReviewQuestionsAsync(
        string userId,
        IReadOnlyList<CurriculumTopic> topics,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        CancellationToken cancellationToken
    )
    {
        if (answeredDimensions.Count == 0)
            return 0;

        var now = timeProvider.GetUtcNow();
        var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
        var plan = await CreatePlanAsync(
            userId,
            StudySessionMode.Review,
            null,
            topics,
            answeredDimensions,
            pausedDimensions,
            new HashSet<StudyQuestionKey>(),
            StudyPlanner.ReviewSessionSize,
            now,
            cancellationToken
        );
        return plan.Count;
    }

    private async Task<StartStudySessionResult> SaveNewSessionAsync(
        string userId,
        string deviceId,
        StudySession session,
        CancellationToken cancellationToken
    )
    {
        if (WantsEndOfSessionRetry)
            session.FirstRoundQuestionCount = session.Questions.Count;
        db.StudySessions.Add(session);
        try
        {
            await db.SaveChangesAsync(cancellationToken);
        }
        catch (DbUpdateException exception) when (IsActiveSessionConflict(exception))
        {
            db.ChangeTracker.Clear();
            var winner = await db
                .StudySessions.AsNoTracking()
                .SingleOrDefaultAsync(
                    item => item.UserId == userId && item.Status == StudySessionStatus.Active,
                    cancellationToken
                );

            if (winner is null)
                throw new StudyConflictException("Çalışma başlatılamadı. Lütfen tekrar deneyin.");

            await EnsureActiveSessionIsOwnedAsync(winner, deviceId, cancellationToken);

            return new StartStudySessionResult(
                false,
                await GetAsync(userId, winner.Id, cancellationToken)
            );
        }

        return new StartStudySessionResult(
            true,
            await GetAsync(userId, session.Id, cancellationToken)
        );
    }

    private static bool IsActiveSessionConflict(DbUpdateException exception) =>
        exception.InnerException
            is PostgresException
            {
                SqlState: PostgresErrorCodes.UniqueViolation,
                ConstraintName: ActiveSessionIndexName
            };

    private const string ActiveSessionIndexName = "IX_StudySessions_UserId";

    private async Task<HashSet<VocabularyMasteryDimension>> LoadPausedDimensionsAsync(
        string userId,
        DateTimeOffset now,
        CancellationToken cancellationToken
    ) =>
        await db
            .UserStudySkillPauses.AsNoTracking()
            .Where(item => item.UserId == userId && item.DeferredUntilUtc > now)
            .Select(item => item.Dimension)
            .ToHashSetAsync(cancellationToken);

    private async Task LockSessionAsync(
        string userId,
        Guid sessionId,
        CancellationToken cancellationToken
    )
    {
        var rows = await db
            .Database.SqlQuery<int>(
                $"""SELECT 1 AS "Value" FROM "StudySessions" WHERE "Id" = {sessionId} AND "UserId" = {userId} FOR UPDATE"""
            )
            .ToListAsync(cancellationToken);
        if (rows.Count == 0)
            throw new StudyNotFoundException();
    }

    private static string Revision(StudySession session) =>
        (session.LastActivityAtUtc.UtcTicks / 10).ToString(CultureInfo.InvariantCulture);

    private static DateTimeOffset NextActivity(DateTimeOffset previous, DateTimeOffset now)
    {
        // PostgreSQL persists timestamps with microsecond precision.
        var ticks = Math.Max(previous.UtcTicks / 10 + 1, now.UtcTicks / 10) * 10;
        return new DateTimeOffset(ticks, TimeSpan.Zero);
    }

    private async Task<StudySession> LoadSessionAsync(
        string userId,
        Guid sessionId,
        string deviceId,
        CancellationToken cancellationToken,
        bool usesRevision = false
    )
    {
        var session =
            await db
                .StudySessions.Include(item => item.CurriculumTopic)
                    .ThenInclude(item => item!.Words)
                .Include(item => item.Questions)
                .AsSplitQuery()
                .SingleOrDefaultAsync(
                    item => item.Id == sessionId && item.UserId == userId,
                    cancellationToken
                )
            ?? throw new StudyNotFoundException();

        if (session.OwnerDeviceId != deviceId)
        {
            if (usesRevision || WantsQuestionPackage)
                throw new StudyConflictException(
                    "Bu çalışma başka bir cihazda açık.",
                    SessionOwnedByAnotherDeviceCode
                );
            throw new StudyNotFoundException();
        }

        return session;
    }

    private Task<StudySession?> LoadContinuationReservationAsync(
        string userId,
        CancellationToken cancellationToken
    ) => LoadContinuationReservationAsync(userId, null, cancellationToken);

    private async Task<StudySession?> LoadContinuationReservationAsync(
        string userId,
        Guid? sessionId,
        CancellationToken cancellationToken
    ) =>
        await db
            .StudySessions.Include(item => item.CurriculumTopic)
                .ThenInclude(item => item!.Words)
            .Include(item => item.Questions)
            .AsSplitQuery()
            .Where(item =>
                item.UserId == userId
                && item.Status == StudySessionStatus.Completed
                && item.ContinuationReservedAtUtc != null
                && (sessionId == null || item.Id == sessionId)
            )
            .OrderByDescending(item => item.ContinuationReservedAtUtc)
            .FirstOrDefaultAsync(cancellationToken);

    private async Task<StudySession?> ReleaseOwnContinuationReservationAsync(
        string userId,
        string deviceId,
        CancellationToken cancellationToken
    )
    {
        var reservation = await LoadContinuationReservationAsync(userId, cancellationToken);
        if (reservation is null)
            return null;

        await EnsureContinuationReservationIsOwnedAsync(reservation, deviceId, cancellationToken);
        reservation.ContinuationReservedAtUtc = null;
        return reservation;
    }

    private async Task EnsureActiveSessionIsOwnedAsync(
        StudySession? session,
        string deviceId,
        CancellationToken cancellationToken
    )
    {
        if (session is null || session.OwnerDeviceId == deviceId)
            return;

        throw new StudyConflictException(
            "Bu çalışma başka bir cihazda açık.",
            SessionOwnedByAnotherDeviceCode
        );
    }

    private async Task EnsureContinuationReservationIsOwnedAsync(
        StudySession session,
        string deviceId,
        CancellationToken cancellationToken
    )
    {
        if (session.OwnerDeviceId == deviceId)
            return;

        throw new StudyConflictException(
            "Bu çalışma başka bir cihazda açık.",
            SessionOwnedByAnotherDeviceCode
        );
    }

    private async Task<StudySessionResponse> ToResponseAsync(
        string userId,
        StudySession session,
        CancellationToken cancellationToken,
        bool includeRevision = false
    )
    {
        var includePackage =
            WantsQuestionPackage && (session.FirstRoundQuestionCount is null || WantsEndOfSessionRetry);
        if (includePackage && httpContextAccessor.HttpContext is { } context)
            context.Response.Headers.CacheControl = "no-store";
        var questions = session.Questions.OrderBy(item => item.GroupIndex).ThenBy(item => item.Position).ToList();
        var answered = questions.Where(item => item.Outcome is not null).ToList();
        var current = questions.FirstOrDefault(item => item.Outcome is null);
        var wordIds = answered.Select(item => item.WordId).Distinct().ToList();
        var nextReview =
            wordIds.Count == 0
                ? null
                : await db
                    .UserWordMastery.AsNoTracking()
                    .Where(item => item.UserId == userId && wordIds.Contains(item.WordId))
                    .MinAsync(item => (DateTimeOffset?)item.NextReviewAtUtc, cancellationToken);

        var answeredDimensions = await LoadAnsweredDimensionsAsync(userId, cancellationToken);
        var completedWordIds = GetCompletedWordIds(answeredDimensions);
        var recognitionWordIds = GetAnsweredWordIds(
            answeredDimensions,
            VocabularyMasteryDimension.WrittenRecognition
        );
        var topic = session.CurriculumTopic is null
            ? null
            : ToTopicResponse(session.CurriculumTopic, completedWordIds, recognitionWordIds);
        var reviewQuestionCount = 0;
        var canContinue = false;
        var canContinueTopic = false;
        if (session.Status == StudySessionStatus.Completed)
        {
            var topics = await LoadCurriculumTopicsAsync(cancellationToken);
            reviewQuestionCount = await CountReviewQuestionsAsync(
                userId,
                topics,
                answeredDimensions,
                cancellationToken
            );
            var now = timeProvider.GetUtcNow();
            var pausedDimensions = await LoadPausedDimensionsAsync(userId, now, cancellationToken);
            var returnTopicId =
                session.Mode == StudySessionMode.Topic
                    ? session.CurriculumTopicId
                    : session.ReturnToCurriculumTopicId;
            var returnTopic = returnTopicId is null
                ? null
                : topics.SingleOrDefault(item => item.Id == returnTopicId);
            canContinueTopic =
                (
                    returnTopic is not null
                    && IsTopicPlannable(returnTopic, answeredDimensions, pausedDimensions)
                )
                || FindCurrentPlannableTopic(topics, answeredDimensions, pausedDimensions)
                    is not null;
            if (WantsSeparateReview)
            {
                var suspendedWork = await db.StudySessions.AsNoTracking()
                    .Where(item => item.UserId == userId && item.Status == StudySessionStatus.Suspended
                        && item.Questions.Any(question => question.Outcome != null))
                    .Select(item => new { item.Mode, Remaining = item.Questions.Count(question => question.Outcome == null) })
                    .ToListAsync(cancellationToken);
                canContinueTopic |= suspendedWork.Any(item => item.Mode == StudySessionMode.Topic);
                if (!WantsQueuedReview)
                    reviewQuestionCount = Math.Max(reviewQuestionCount,
                        suspendedWork.Where(item => item.Mode == StudySessionMode.Review).Sum(item => item.Remaining));
            }
            canContinue = reviewQuestionCount > 0 || canContinueTopic;
        }

        return new StudySessionResponse(
            session.Id,
            session.Status,
            session.Mode,
            topic,
            new StudyProgressResponse(
                answered.Count,
                questions.Count,
                answered.Count(item => item.Outcome == StudyOutcome.Correct),
                answered.Count(item => item.Outcome == StudyOutcome.Review),
                answered.Count(item => item.Outcome == StudyOutcome.Wrong)
            ),
            current is null ? null : ToQuestionResponse(current),
            new StudySummaryResponse(
                wordIds.Count(completedWordIds.Contains),
                answered
                    .Where(item => !item.IsIntroduction && !item.IsRetry)
                    .Select(item => item.WordId)
                    .Distinct()
                    .Count(),
                nextReview,
                topic?.IsCompleted ?? false,
                reviewQuestionCount,
                canContinue,
                answered
                    .Where(item => item.GroupIndex is null || !item.IsRetry)
                    .Select(item => new StudyResultItemResponse(
                        item.WordId,
                        item.Dimension,
                        item.PromptSnapshot,
                        item.CorrectAnswerSnapshot,
                        item.SelectedIndex is not null && item.Options is not null
                            ? item.Options[item.SelectedIndex.Value]
                            : item.SelectedText,
                        item.Outcome!.Value,
                        item.IsIntroduction
                    ))
                    .ToList(),
                canContinueTopic
            ),
            includeRevision || includePackage ? Revision(session) : null,
            includePackage
                ? questions
                    .Where(item => item.Outcome is null && (current?.GroupIndex is not int group
                        || item.GroupIndex <= group + 1))
                    .Select(item => new StudyPackagedQuestionResponse(
                        ToQuestionResponse(item),
                        item.CorrectAnswerSnapshot,
                        item.CorrectIndex,
                        item.AcceptedAnswersSnapshot
                    ))
                    .ToList()
                : null,
            session.FirstRoundQuestionCount,
            current?.GroupIndex is int groupIndex
                ? questions.Count(item => item.GroupIndex == groupIndex && !item.IsRetry)
                : null,
            current?.GroupIndex is int currentGroup && questions.Any(item => item.GroupIndex > currentGroup)
        );
    }

    private static StudyQuestionResponse ToQuestionResponse(StudySessionQuestion question) =>
        new(
            question.Position,
            question.WordId,
            question.Dimension,
            question.Kind,
            question.PromptSnapshot,
            question.Options ?? [],
            question.IsIntroduction,
            question.GroupIndex,
            question.IsRetry
        );
}
