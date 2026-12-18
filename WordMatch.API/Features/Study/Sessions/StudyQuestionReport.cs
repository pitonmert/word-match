using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;
using WordMatch.API.Features.Auth;

namespace WordMatch.API.Features.Study;

public sealed class StudyQuestionReport
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public required string UserId { get; set; }
    public Guid StudySessionId { get; set; }
    public int Position { get; set; }
    public int WordId { get; set; }
    public required string ImportKey { get; set; }
    public required string Snapshot { get; set; }
    public DateTimeOffset CapturedAtUtc { get; set; }
    public DateTimeOffset ReceivedAtUtc { get; set; }
    public DateTimeOffset? ReviewedAtUtc { get; set; }
    public ApplicationUser User { get; set; } = null!;
}

public sealed class StudyQuestionReportConfiguration
    : IEntityTypeConfiguration<StudyQuestionReport>
{
    public void Configure(EntityTypeBuilder<StudyQuestionReport> builder)
    {
        builder.HasIndex(item => new { item.StudySessionId, item.Position })
            .IsUnique();
        builder.HasIndex(item => new { item.UserId, item.ReviewedAtUtc });
        builder.Property(item => item.Snapshot).HasColumnType("jsonb");
        builder.HasOne(item => item.User).WithMany()
            .HasForeignKey(item => item.UserId).OnDelete(DeleteBehavior.Cascade);
    }
}

public sealed record ReportStudyQuestionRequest(
    int Position,
    int WordId,
    DateTimeOffset CapturedAtUtc,
    string? Draft = null,
    string? WrittenAnswer = null,
    int? SelectedIndex = null,
    StudyOutcome? Outcome = null
);
