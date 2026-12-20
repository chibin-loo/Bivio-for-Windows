// LaTeX helpers for the interface: outline, Insert menu, command completion.

import type { CompletionContext, CompletionResult, Completion } from "@codemirror/autocomplete";
import { snippetCompletion } from "@codemirror/autocomplete";

export interface OutlineItem {
  level: number;
  title: string;
  line: number;
}

const LEVELS: Record<string, number> = { part: 0, chapter: 1, section: 2, subsection: 3, subsubsection: 4 };

/** Sectioning commands in a source file, skipping commented-out lines. */
export function outline(text: string): OutlineItem[] {
  const items: OutlineItem[] = [];
  const re = /\\(part|chapter|section|subsection|subsubsection)\*?\s*(?:\[[^\]]*\])?\s*\{/g;
  const lines = text.split("\n");
  lines.forEach((raw, i) => {
    const line = raw.replace(/(^|[^\\])%.*$/, "$1");
    re.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = re.exec(line))) {
      // The title up to the matching brace (titles can contain {…}).
      let depth = 1;
      let j = m.index + m[0].length;
      const start = j;
      while (j < line.length && depth > 0) {
        if (line[j] === "{") depth++;
        else if (line[j] === "}") depth--;
        j++;
      }
      const title = line.slice(start, depth === 0 ? j - 1 : j).replace(/\\[A-Za-z]+\*?\s*/g, "").replace(/[{}]/g, "").trim();
      items.push({ level: LEVELS[m[1]], title: title || "(untitled)", line: i + 1 });
    }
  });
  return items;
}

/** The Insert menu: title and text. "${}" marks where the cursor goes. */
export const INSERTS: { title: string; text: string }[] = [
  { title: "Section", text: "\\section{${}}\n" },
  { title: "Subsection", text: "\\subsection{${}}\n" },
  { title: "Inline math", text: "$${}$" },
  { title: "Equation", text: "\\begin{equation}\n  ${}\n  \\label{eq:}\n\\end{equation}\n" },
  { title: "Aligned equations", text: "\\begin{align}\n  ${} &= \\\\\n    &= \n\\end{align}\n" },
  { title: "Bulleted list", text: "\\begin{itemize}\n  \\item ${}\n  \\item \n\\end{itemize}\n" },
  { title: "Numbered list", text: "\\begin{enumerate}\n  \\item ${}\n  \\item \n\\end{enumerate}\n" },
  { title: "Figure", text: "\\begin{figure}[htbp]\n  \\centering\n  \\includegraphics[width=0.8\\linewidth]{${}}\n  \\caption{}\n  \\label{fig:}\n\\end{figure}\n" },
  { title: "Table", text: "\\begin{table}[htbp]\n  \\centering\n  \\begin{tabular}{lll}\n    \\hline\n    ${} &  &  \\\\\n    \\hline\n     &  &  \\\\\n    \\hline\n  \\end{tabular}\n  \\caption{}\n  \\label{tab:}\n\\end{table}\n" },
  { title: "Bold", text: "\\textbf{${}}" },
  { title: "Italic", text: "\\emph{${}}" },
  { title: "Footnote", text: "\\footnote{${}}" },
];

// Commands and how many {} arguments they take (from Sources/Snippets.swift).
const COMMANDS: Record<string, number> = {
  frac: 2, dfrac: 2, tfrac: 2, binom: 2, href: 2, textcolor: 2, colorbox: 2,
  sqrt: 1, text: 1, textbf: 1, textit: 1, texttt: 1, textsc: 1, textrm: 1, emph: 1, underline: 1,
  mathbf: 1, mathrm: 1, mathit: 1, mathsf: 1, mathtt: 1, mathbb: 1, mathcal: 1, mathfrak: 1, mathscr: 1,
  boldsymbol: 1, operatorname: 1, vec: 1, hat: 1, widehat: 1, bar: 1, overline: 1, tilde: 1, widetilde: 1,
  dot: 1, ddot: 1, underbrace: 1, overbrace: 1,
  part: 1, chapter: 1, section: 1, subsection: 1, subsubsection: 1, paragraph: 1,
  label: 1, ref: 1, eqref: 1, pageref: 1, autoref: 1, cref: 1, Cref: 1,
  cite: 1, citep: 1, citet: 1, footnote: 1, caption: 1, includegraphics: 1, url: 1,
  input: 1, include: 1, usepackage: 1, documentclass: 1, title: 1, author: 1, date: 1,
  item: 0, maketitle: 0, tableofcontents: 0, centering: 0, newpage: 0, clearpage: 0, noindent: 0, hline: 0,
  alpha: 0, beta: 0, gamma: 0, delta: 0, epsilon: 0, varepsilon: 0, theta: 0, lambda: 0, mu: 0, pi: 0, sigma: 0, phi: 0, omega: 0,
  Gamma: 0, Delta: 0, Theta: 0, Lambda: 0, Pi: 0, Sigma: 0, Phi: 0, Omega: 0,
  sum: 0, prod: 0, int: 0, iint: 0, oint: 0, lim: 0, infty: 0, partial: 0, nabla: 0, cdot: 0, times: 0, leq: 0, geq: 0, neq: 0, approx: 0, equiv: 0,
  rightarrow: 0, leftarrow: 0, Rightarrow: 0, Leftrightarrow: 0, mapsto: 0, in: 0, notin: 0, subset: 0, subseteq: 0, cup: 0, cap: 0, forall: 0, exists: 0,
  left: 0, right: 0, quad: 0, qquad: 0, ldots: 0, cdots: 0,
};
const ENVIRONMENTS = [
  "equation", "equation*", "align", "align*", "gather", "itemize", "enumerate", "description", "figure", "table", "tabular",
  "center", "abstract", "quote", "verbatim", "minipage", "theorem", "lemma", "proof", "cases", "pmatrix", "bmatrix", "matrix", "document",
];

function commandOptions(): Completion[] {
  return Object.entries(COMMANDS).map(([name, args]) =>
    args === 0
      ? { label: "\\" + name, type: "keyword" }
      : snippetCompletion("\\" + name + Array.from({ length: args }, (_, i) => `{\${${i + 1}}}`).join(""), { label: "\\" + name, type: "function" }),
  );
}
const COMMAND_OPTIONS = commandOptions();
const ENV_OPTIONS: Completion[] = ENVIRONMENTS.map((env) =>
  snippetCompletion(`\\begin{${env}}\n\t\${}\n\\end{${env}}`, { label: `\\begin{${env}}`, type: "class" }),
);

/** Completes \commands, \begin{environments} and \ref/\cite keys from labels in the text. */
export function latexCompletions(ctx: CompletionContext): CompletionResult | null {
  const ref = ctx.matchBefore(/\\(?:ref|eqref|autoref|cref|Cref|pageref)\{[^}]*/);
  if (ref) {
    const labels = new Set<string>();
    for (const m of ctx.state.doc.toString().matchAll(/\\label\{([^}]+)\}/g)) labels.add(m[1]);
    return { from: ref.from + ref.text.indexOf("{") + 1, options: [...labels].map((l) => ({ label: l, type: "variable" })), validFor: /^[^}]*$/ };
  }
  const word = ctx.matchBefore(/\\[A-Za-z]*/);
  if (!word || (word.from === word.to && !ctx.explicit)) return null;
  return { from: word.from, options: [...ENV_OPTIONS, ...COMMAND_OPTIONS], validFor: /^\\[A-Za-z{]*$/ };
}

/** Shortcuts.swift's formatting commands: what goes before and after the selection, and the
 * placeholder used (and selected) when nothing is. */
const WRAPS: Record<string, [string, string, string]> = {
  bold: ["\\textbf{", "}", "text"],
  italic: ["\\textit{", "}", "text"],
  math: ["\\(", "\\)", "x"],
  fraction: ["\\frac{", "}{denominator}", "numerator"],
  reference: ["\\ref{", "}", "label"],
  section: ["\\section{", "}\n", "Section title"],
  equation: ["\\begin{equation}\n    ", "\n\\end{equation}\n", "E = mc^2"],
  figure: ["\\begin{figure}[htbp]\n    \\centering\n    % \\includegraphics[width=0.8\\linewidth]{figure.pdf}\n    \\caption{", "}\n\\end{figure}\n", "Your caption"],
  list: ["\\begin{itemize}\n    \\item ", "\n    \\item Second item\n\\end{itemize}\n", "First item"],
  table: ["\\begin{tabular}{ll}\n    ", " & Value \\\\\n    First & 1 \\\\\n\\end{tabular}\n", "Heading"],
};
export const COMMAND_IDS = ["bold", "italic", "comment", "section", "equation", "figure", "list", "table", "math", "fraction", "reference"];

export interface Edit { from: number; to: number; insert: string; select: { anchor: number; head: number } }

/** The edit a formatting command makes to [from, to) of `text`. */
export function formatCommand(id: string, text: string, from: number, to: number): Edit | null {
  if (id === "comment") {
    // Comment or uncomment whole lines, keeping indentation.
    const start = text.lastIndexOf("\n", from - 1) + 1;
    const last = to > from ? to - 1 : from;
    let end = text.indexOf("\n", last);
    if (end < 0) end = text.length;
    const lines = text.slice(start, end).split("\n");
    const nonempty = lines.filter((l) => l.trim());
    const uncomment = nonempty.length > 0 && nonempty.every((l) => l.trimStart().startsWith("%"));
    const out = lines.map((l) => {
      if (!l.trim()) return l;
      const indent = l.match(/^[ \t]*/)![0];
      const rest = l.slice(indent.length);
      return indent + (uncomment ? rest.slice(rest.startsWith("% ") ? 2 : 1) : "% " + rest);
    }).join("\n");
    return { from: start, to: end, insert: out, select: { anchor: start, head: start + out.length } };
  }
  const wrap = WRAPS[id];
  if (!wrap) return null;
  const [before, after, placeholder] = wrap;
  // Again on the selection it wrapped: takes the wrapper off.
  if (["bold", "italic", "math"].includes(id) && from >= before.length && text.slice(from - before.length, from) === before && text.slice(to, to + after.length) === after) {
    const start = from - before.length;
    return { from: start, to: to + after.length, insert: text.slice(from, to), select: { anchor: start, head: start + to - from } };
  }
  const inner = to > from ? text.slice(from, to) : placeholder;
  return { from, to, insert: before + inner + after, select: { anchor: from + before.length, head: from + before.length + inner.length } };
}

const MATH_ENVIRONMENTS = new Set(["math", "displaymath", "equation", "align", "alignat", "gather", "multline", "eqnarray", "flalign"]);

/** Whether text placed after `before` is in math (AppSymbols.swift, symbolMathContext): the usual
 *  delimiters and environments, not custom macros. */
export function inMath(before: string): boolean {
  let dollar = 0, bracket = false, environments = 0;
  for (const m of before.matchAll(/%.*|\\(begin|end)\{([^}]*)\}|\\[A-Za-z]+|\\[^A-Za-z]|\$\$?/g)) {
    const t = m[0];
    if (m[1]) {
      if (MATH_ENVIRONMENTS.has(m[2].replace(/\*$/, ""))) environments = Math.max(0, environments + (m[1] === "begin" ? 1 : -1));
    } else if (t === "\\(" || t === "\\[") bracket = true;
    else if (t === "\\)" || t === "\\]") bracket = false;
    // $$ in $a$$b$ ends one formula and starts the next.
    else if (t[0] === "$" && !(dollar === 1 && t === "$$")) dollar = dollar === t.length ? 0 : t.length;
  }
  return dollar !== 0 || bracket || environments > 0;
}

export type SymbolFormat = "automatic" | "command_only" | "inline_math";

/** A symbol's command as it goes between `before` and `after`: math symbols get $…$ outside math
 *  and text symbols \mbox{…} inside it, unless the format says otherwise. */
export function symbolText(s: { command: string; math: boolean; text: boolean }, format: SymbolFormat, before: string, after: string): string {
  let out = s.command;
  if (format === "inline_math") out = s.math ? `$${s.command}$` : `$\\mbox{${s.command}}$`;
  else if (format === "automatic" && s.math !== s.text) {
    const math = inMath(before);
    if (s.math && !math) out = `$${s.command}$`;
    else if (s.text && math) out = `\\mbox{${s.command}}`;
  }
  // \alpha before a letter would become another command.
  return /[A-Za-z]$/.test(out) && /^[A-Za-z]/.test(after) ? out + " " : out;
}
