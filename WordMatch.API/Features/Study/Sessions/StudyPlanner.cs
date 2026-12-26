using WordMatch.API.Features.Words;

namespace WordMatch.API.Features.Study;

public sealed class StudyPlanner
{
    public const int ReviewSessionSize = 10;
    public const int TopicSessionWordLimit = 5;
    public const int TopicSessionReviewLimit = 5;

    public static readonly IReadOnlyList<VocabularyMasteryDimension> SupportedDimensions =
    [
        VocabularyMasteryDimension.WrittenRecognition,
        VocabularyMasteryDimension.WrittenRecall,
    ];

    public IReadOnlyList<PlannedStudyQuestion> CreateTopicPlan(
        IReadOnlyList<CurriculumWordCandidate> topicWords,
        IReadOnlySet<StudyQuestionKey> answeredDimensions,
        IReadOnlySet<VocabularyMasteryDimension> deferredDimensions,
        IReadOnlySet<StudyQuestionKey> excludedQuestions,
        int wordLimit = int.MaxValue,
        bool wholeTopic = false
    )
    {
        var allowedDimensions = ResolveAllowedDimensions(deferredDimensions);
        var eligible = topicWords
            .OrderBy(item => item.LearningGroupSortOrder)
            .ThenBy(item => item.WordSortOrder)
            .Where(candidate => allowedDimensions.Any(dimension =>
                !answeredDimensions.Contains(new StudyQuestionKey(candidate.Word.Id, dimension))
                && !excludedQuestions.Contains(new StudyQuestionKey(candidate.Word.Id, dimension))))
            .ToList();
        if (wholeTopic)
        {
            return eligible.Chunk(TopicSessionWordLimit).Index()
                .SelectMany(group => PlanGroup(group.Item, group.Index))
                .ToList();
        }

        return PlanGroup(eligible
            .TakeWhile(item => item.LearningGroupSortOrder == eligible[0].LearningGroupSortOrder)
            .Take(wordLimit).ToList(), null);

        List<PlannedStudyQuestion> PlanGroup(IReadOnlyList<CurriculumWordCandidate> groupWords, int? groupIndex)
        {
            var selected = new List<PlannedStudyQuestion>();
            var recognition = VocabularyMasteryDimension.WrittenRecognition;
            var recall = VocabularyMasteryDimension.WrittenRecall;
            if (allowedDimensions.Contains(recognition))
            {
                foreach (var candidate in groupWords)
                    Add(candidate.Word, recognition);
            }

            if (allowedDimensions.Contains(recall))
            {
                var shuffledRecallWords = groupWords
                    .Where(candidate =>
                        !answeredDimensions.Contains(new StudyQuestionKey(candidate.Word.Id, recall))
                    )
                    .ToList();
                Shuffle(shuffledRecallWords);
                while (shuffledRecallWords.Count > 0)
                {
                    var index = shuffledRecallWords.FindIndex(candidate =>
                        !selected.TakeLast(2).Any(item => item.Word.Id == candidate.Word.Id));
                    if (index < 0)
                        index = 0;
                    Add(shuffledRecallWords[index].Word, recall);
                    shuffledRecallWords.RemoveAt(index);
                }
            }

            return selected;

            void Add(Word word, VocabularyMasteryDimension dimension)
            {
                var key = new StudyQuestionKey(word.Id, dimension);
                if (answeredDimensions.Contains(key) || excludedQuestions.Contains(key))
                    return;

                selected.Add(new PlannedStudyQuestion(word, dimension, true, groupIndex));
            }
        }
    }

    public IReadOnlyList<PlannedStudyQuestion> CreateReviewPlan(
        IReadOnlyList<UserWordMastery> masteries,
        IReadOnlySet<VocabularyMasteryDimension> deferredDimensions,
        IReadOnlySet<StudyQuestionKey> excludedQuestions,
        DateTimeOffset now,
        int limit = ReviewSessionSize,
        bool recallFirst = false
    )
    {
        var allowedDimensions = ResolveAllowedDimensions(deferredDimensions);
        var plan = masteries
            .Where(item =>
                allowedDimensions.Contains(item.Dimension)
                && item.NextReviewAtUtc <= now
                && !excludedQuestions.Contains(new StudyQuestionKey(item.WordId, item.Dimension))
            )
            .OrderBy(item => item.NextReviewAtUtc)
            .ThenBy(item => item.Stage)
            .ThenBy(item => item.WordId)
            .ThenBy(item => item.Dimension)
            .Take(limit)
            .Select(item => new PlannedStudyQuestion(item.Word, item.Dimension, false))
            .ToList();
        if (!recallFirst)
            return plan;

        var ordered = new List<PlannedStudyQuestion>();
        while (plan.Count > 0)
        {
            var index = plan.FindIndex(item =>
                !ordered.TakeLast(2).Any(previous => previous.Word.Id == item.Word.Id)
                && (item.Dimension == VocabularyMasteryDimension.WrittenRecall
                    || !plan.Any(other => other.Word.Id == item.Word.Id
                        && other.Dimension == VocabularyMasteryDimension.WrittenRecall)));
            if (index < 0)
                index = plan.FindIndex(item => item.Dimension == VocabularyMasteryDimension.WrittenRecall);
            if (index < 0)
                index = 0;
            ordered.Add(plan[index]);
            plan.RemoveAt(index);
        }
        return ordered;
    }

    public static IReadOnlyList<VocabularyMasteryDimension> ResolveAllowedDimensions(
        IReadOnlySet<VocabularyMasteryDimension> deferredDimensions
    )
    {
        var allowed = SupportedDimensions
            .Where(dimension => !deferredDimensions.Contains(dimension))
            .ToList();
        if (allowed.Count == 0)
            throw new StudyConflictException("Bu oturumda en az bir soru türü açık kalmalıdır.");

        return allowed;
    }

    private static void Shuffle<T>(IList<T> values)
    {
        for (var index = values.Count - 1; index > 0; index--)
        {
            var swapIndex = Random.Shared.Next(index + 1);
            (values[index], values[swapIndex]) = (values[swapIndex], values[index]);
        }
    }
}

public readonly record struct StudyQuestionKey(int WordId, VocabularyMasteryDimension Dimension);

public sealed record CurriculumWordCandidate(
    Word Word,
    int TopicSortOrder,
    int LearningGroupSortOrder,
    int WordSortOrder
);

public sealed record PlannedStudyQuestion(
    Word Word,
    VocabularyMasteryDimension Dimension,
    bool IsIntroduction,
    int? GroupIndex = null
);
