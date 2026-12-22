using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace WordMatch.API.Migrations
{
    /// <inheritdoc />
    public partial class AddSuspendedStudySessions : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropCheckConstraint(
                name: "CK_StudySessions_Status",
                table: "StudySessions");

            migrationBuilder.CreateIndex(
                name: "IX_StudySessions_UserId_CurriculumTopicId",
                table: "StudySessions",
                columns: new[] { "UserId", "CurriculumTopicId" },
                unique: true,
                filter: "\"Mode\" = 'Topic' AND \"Status\" IN ('Active', 'Suspended')");

            migrationBuilder.CreateIndex(
                name: "IX_StudySessions_UserId_Mode",
                table: "StudySessions",
                columns: new[] { "UserId", "Mode" },
                unique: true,
                filter: "\"Mode\" = 'Review' AND \"Status\" IN ('Active', 'Suspended')");

            migrationBuilder.AddCheckConstraint(
                name: "CK_StudySessions_Status",
                table: "StudySessions",
                sql: "\"Status\" IN ('Active', 'Suspended', 'Completed', 'Abandoned')");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropIndex(
                name: "IX_StudySessions_UserId_CurriculumTopicId",
                table: "StudySessions");

            migrationBuilder.DropIndex(
                name: "IX_StudySessions_UserId_Mode",
                table: "StudySessions");

            migrationBuilder.DropCheckConstraint(
                name: "CK_StudySessions_Status",
                table: "StudySessions");

            migrationBuilder.AddCheckConstraint(
                name: "CK_StudySessions_Status",
                table: "StudySessions",
                sql: "\"Status\" IN ('Active', 'Completed', 'Abandoned')");
        }
    }
}
