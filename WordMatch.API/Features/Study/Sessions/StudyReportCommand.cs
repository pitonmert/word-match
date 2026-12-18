using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using WordMatch.API.Data;

namespace WordMatch.API.Features.Study;

public static class StudyReportCommand
{
    public static async Task RunAsync(ApplicationDbContext db, string[] args, TextWriter writer)
    {
        if (args is not ["reports", "export", _] &&
            (args is not ["reports", "review", _, _] || !Guid.TryParse(args[3], out _)))
            throw new ArgumentException("Use reports export <username> or reports review <username> <report-id>.");

        var userId = await db.Users.Where(user => user.NormalizedUserName == args[2].ToUpperInvariant())
            .Select(user => user.Id).SingleOrDefaultAsync()
            ?? throw new InvalidOperationException("Account not found.");
        var pending = db.StudyQuestionReports.Where(report =>
            report.UserId == userId && report.ReviewedAtUtc == null);
        if (args[1] == "review")
        {
            var id = Guid.Parse(args[3]);
            var updated = await pending.Where(report => report.Id == id)
                .ExecuteUpdateAsync(update => update.SetProperty(report => report.ReviewedAtUtc, DateTimeOffset.UtcNow));
            writer.WriteLine(updated == 1 ? "Report reviewed." : "No pending report found.");
            return;
        }

        var reports = await pending.AsNoTracking().OrderBy(report => report.ReceivedAtUtc).ToListAsync();
        var output = reports.Select(report => new
        {
            report.Id,
            report.StudySessionId,
            report.Position,
            report.WordId,
            report.ImportKey,
            report.CapturedAtUtc,
            report.ReceivedAtUtc,
            Snapshot = JsonSerializer.Deserialize<JsonElement>(report.Snapshot),
        });
        writer.WriteLine(JsonSerializer.Serialize(output, new JsonSerializerOptions(JsonSerializerDefaults.Web)
        {
            WriteIndented = true,
        }));
    }
}
