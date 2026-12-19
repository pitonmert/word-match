import type { QuestionOutcome } from "@/features/question-session/types";

export function AnswerAnnouncement({
  isLastQuestion,
  outcome,
  automatic = outcome === "Correct" && !isLastQuestion,
  nextLabel = isLastQuestion ? "Sonuçları gör" : "Devam et",
}: {
  isLastQuestion: boolean;
  outcome: QuestionOutcome | null;
  automatic?: boolean;
  nextLabel?: string;
}) {
  if (!outcome) return null;

  const result =
    outcome === "Correct"
      ? "Doğru cevap."
      : outcome === "Wrong"
        ? "Yanlış cevap. Doğru cevap gösteriliyor."
        : "Cevap gösterildi.";
  const nextStep = automatic
    ? "Sonraki soru otomatik olarak yüklenecek."
    : "İlerlemek için " + nextLabel + " düğmesini kullanın.";

  return (
    <p aria-atomic="true" aria-live="polite" className="sr-only">
      {result} {nextStep}
    </p>
  );
}
