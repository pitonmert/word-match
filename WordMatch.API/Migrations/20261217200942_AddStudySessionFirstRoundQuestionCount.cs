using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace WordMatch.API.Migrations
{
    /// <inheritdoc />
    public partial class AddStudySessionFirstRoundQuestionCount : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<int>(
                name: "FirstRoundQuestionCount",
                table: "StudySessions",
                type: "integer",
                nullable: true);

            migrationBuilder.AddColumn<bool>(
                name: "IsRetry",
                table: "StudySessionQuestions",
                type: "boolean",
                nullable: false,
                defaultValue: false);

            ReplaceQuestionIndex(migrationBuilder, "NOT \"IsRetry\"");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            ReplaceQuestionIndex(migrationBuilder, null);

            migrationBuilder.DropColumn(
                name: "IsRetry",
                table: "StudySessionQuestions");

            migrationBuilder.DropColumn(
                name: "FirstRoundQuestionCount",
                table: "StudySessions");
        }

        private static void ReplaceQuestionIndex(MigrationBuilder migrationBuilder, string filter)
        {
            const string index = "IX_StudySessionQuestions_StudySessionId_WordId_Dimension";
            const string table = "StudySessionQuestions";
            migrationBuilder.DropIndex(name: index, table: table);
            migrationBuilder.CreateIndex(
                name: index,
                table: table,
                columns: new[] { "StudySessionId", "WordId", "Dimension" },
                unique: true,
                filter: filter);
        }
    }
}
