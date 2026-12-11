// Ručna proba pitanja nad kuvarima sa pravim AI ključevima (nije u CI-ju).
//
//   deno run --allow-net --allow-env --allow-read --allow-write \
//     supabase/functions/cookbook-ask/eval/run.ts [--out izvestaj.json] [--pause-ms 2000]
//
// Potrebno: GEMINI_API_KEY (embedding, isti model kao u bazi) i bar jedan
// ključ iz tekstualnog lanca (GEMINI_API_KEY, GROQ_API_KEY ili
// OPENROUTER_API_KEY; redosled po AI_PROVIDER_ORDER). Opciono
// EMBEDDING_MODEL i COOKBOOK_MIN_SCORE, isto kao funkcija cookbook-ask.
// Ključevi se nigde ne ispisuju. Izlaz je 0 samo ako sva pitanja prođu.

import {
  createEmbedder,
  DEFAULT_EMBEDDING_MODEL,
} from "../../cookbook-process/embed.ts";
import { createGenerator } from "../generate.ts";
import {
  type AnswerableCase,
  type Book,
  type CaseResult,
  runEval,
  type UnanswerableCase,
} from "./score.ts";

const here = new URL(".", import.meta.url);
const books = JSON.parse(
  await Deno.readTextFile(new URL("probne-knjige.json", here)),
).books as Book[];
const questions = JSON.parse(
  await Deno.readTextFile(new URL("pitanja.json", here)),
) as { answerable: AnswerableCase[]; unanswerable: UnanswerableCase[] };

function arg(name: string): string | undefined {
  const i = Deno.args.indexOf(name);
  return i === -1 ? undefined : Deno.args[i + 1];
}
const out = arg("--out");
const pauseMs = Number(arg("--pause-ms") ?? 2000);

const env = (name: string) => Deno.env.get(name);
const apiKey = env("GEMINI_API_KEY") ?? "";
if (!apiKey) {
  console.error("Nedostaje GEMINI_API_KEY (potreban za embedding).");
  Deno.exit(2);
}
const embed = createEmbedder({
  apiKey,
  model: env("EMBEDDING_MODEL") || DEFAULT_EMBEDDING_MODEL,
});
const generate = createGenerator({ env });
const minScore = Number(env("COOKBOOK_MIN_SCORE")) || 0.55;
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

const show = (r: CaseResult) => {
  const mark = r.pass ? "OK " : "NE ";
  const src = r.sources.map((s) => `${s.book} str. ${s.page}`).join("; ") ||
    "-";
  const exp = r.expected
    ? `${r.expected.book} str. ${r.expected.page}`
    : "nema odgovora";
  console.log(
    `${mark} ${r.id}  ${r.question}\n     očekivano: ${exp}\n     dobijeno:  ${
      r.status === "error" ? "greška " + r.error : r.status
    } | ${src}\n     odgovor:   ${r.answer.replace(/\s+/g, " ")}`,
  );
};

const { results, summary } = await runEval(
  {
    embedDocuments: (texts) => embed(texts, "document"),
    embedQuery: async (text) => {
      if (pauseMs > 0) await sleep(pauseMs);
      return (await embed([text], "query"))[0];
    },
    generate,
    minScore,
  },
  books,
  [...questions.answerable, ...questions.unanswerable],
  show,
);

console.log(
  `\nTačna knjiga i strana: ${summary.answerablePass} od ${summary.answerable}` +
    ` (samo tačna strana, bez viška: ${summary.onlyExpected})` +
    `\nOdgovor sadrži očekivanu činjenicu: ${summary.factFound} od ${summary.answerable}` +
    `\nBez odgovora u knjigama kaže „ne znam“: ${summary.unanswerablePass} od ${summary.unanswerable}` +
    `\nGreške provajdera: ${summary.errors}` +
    `\nPrag sličnosti: ${minScore}`,
);

if (out) {
  await Deno.writeTextFile(
    out,
    JSON.stringify(
      { date: new Date().toISOString(), minScore, summary, results },
      null,
      2,
    ),
  );
}

const allPass = summary.answerablePass === summary.answerable &&
  summary.unanswerablePass === summary.unanswerable;
Deno.exit(allPass ? 0 : 1);
