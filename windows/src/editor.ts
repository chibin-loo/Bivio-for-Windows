// The source editor: CodeMirror 6 with LaTeX highlighting, search (Ctrl+F), completion,
// bracket matching and the system spell checker.

import { EditorState, type Extension } from "@codemirror/state";
import {
  EditorView, keymap, lineNumbers, highlightActiveLine, highlightActiveLineGutter, drawSelection, highlightSpecialChars, rectangularSelection,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { StreamLanguage, bracketMatching, syntaxHighlighting, HighlightStyle, indentOnInput } from "@codemirror/language";
import { stexMath } from "@codemirror/legacy-modes/mode/stex";
import { searchKeymap, highlightSelectionMatches, openSearchPanel } from "@codemirror/search";
import { autocompletion, closeBrackets, closeBracketsKeymap, completionKeymap, snippet } from "@codemirror/autocomplete";
import { tags as t } from "@lezer/highlight";
import { latexCompletions, formatCommand, symbolText, type SymbolFormat } from "./latex";

const highlight = HighlightStyle.define([
  // Colors come from the color scheme (style.css), so Settings changes them without a reload.
  { tag: t.keyword, color: "var(--hl-command)" },
  { tag: t.tagName, color: "var(--hl-command)", fontWeight: "600" },
  { tag: t.comment, color: "var(--hl-comment)", fontStyle: "italic" },
  { tag: [t.bracket, t.paren, t.brace], color: "var(--hl-bracket)" },
  { tag: t.atom, color: "var(--hl-math)" },
  { tag: t.number, color: "var(--hl-number)" },
  { tag: t.string, color: "var(--hl-number)" },
  { tag: t.variableName, color: "var(--hl-variable)" },
  { tag: t.special(t.variableName), color: "var(--hl-math)" },
]);

const theme = EditorView.theme({
  "&": { height: "100%", fontSize: "var(--ed-size)", background: "var(--ed-bg)", color: "var(--ed-fg)" },
  ".cm-scroller": { fontFamily: "var(--ed-font)", lineHeight: "var(--ed-line)" },
  ".cm-content": { padding: "10px 0", caretColor: "var(--ed-fg)" },
  ".cm-cursor": { borderLeftColor: "var(--ed-fg)" },
  ".cm-gutters": { background: "transparent", border: "none", color: "var(--ed-gutter)" },
  ".cm-activeLine": { background: "var(--ed-active)" },
  ".cm-activeLineGutter": { background: "transparent", color: "var(--ed-fg)" },
  "&.cm-focused .cm-selectionBackground, .cm-selectionBackground": { background: "var(--accent-soft) !important" },
  ".cm-flash": { background: "rgba(255, 214, 102, 0.55)" },
});

export interface EditorHooks {
  onChange: () => void;
  /** Ctrl+click (⌘-click on macOS) on a line: show it in the PDF. */
  onShowInPdf?: (line: number) => void;
}

export class SourceEditor {
  readonly view: EditorView;
  private suppress = false;

  constructor(parent: HTMLElement, hooks: EditorHooks) {
    this.view = new EditorView({ parent, state: EditorState.create({ doc: "", extensions: this.extensions(hooks) }) });
  }

  private extensions(hooks: EditorHooks): Extension[] {
    return [
      lineNumbers(), highlightActiveLineGutter(), highlightSpecialChars(), history(), drawSelection(), indentOnInput(),
      bracketMatching(), closeBrackets(), autocompletion({ override: [latexCompletions], icons: false }), rectangularSelection(),
      highlightActiveLine(), highlightSelectionMatches(),
      StreamLanguage.define(stexMath), syntaxHighlighting(highlight), theme, EditorView.lineWrapping,
      EditorView.contentAttributes.of({ spellcheck: "true", autocorrect: "off", autocapitalize: "off" }),
      // The window runs the shortcuts in shortcuts.ts before the editor sees the keys. CodeMirror's own
      // commands on their default keys are left out, so a shortcut changed or cleared does nothing there.
      keymap.of([...closeBracketsKeymap, ...defaultKeymap.filter((k) => !["Mod-i", "Mod-/", "Mod-Enter"].includes(k.key ?? "")), ...searchKeymap, ...historyKeymap, ...completionKeymap, indentWithTab]),
      EditorView.domEventHandlers({
        mousedown: (e, view) => {
          if (!(e.ctrlKey || e.metaKey) || e.altKey || e.shiftKey || e.button !== 0 || !hooks.onShowInPdf) return false;
          const pos = view.posAtCoords({ x: e.clientX, y: e.clientY });
          if (pos === null) return false;
          e.preventDefault();
          hooks.onShowInPdf(view.state.doc.lineAt(pos).number);
          return true;
        },
      }),
      EditorView.updateListener.of((u) => {
        if (u.docChanged && !this.suppress) hooks.onChange();
      }),
    ];
  }

  get text() {
    return this.view.state.doc.toString();
  }

  /** Replaces the whole text (a newly opened file): fresh undo history, cursor at the top. */
  load(text: string, hooks: EditorHooks) {
    this.suppress = true;
    this.view.setState(EditorState.create({ doc: text, extensions: this.extensions(hooks) }));
    this.suppress = false;
  }

  /** Takes in a change made by another program, keeping the cursor where it was when it can. */
  reload(text: string) {
    const head = Math.min(this.view.state.selection.main.head, text.length);
    this.suppress = true;
    this.view.dispatch({ changes: { from: 0, to: this.view.state.doc.length, insert: text }, selection: { anchor: head } });
    this.suppress = false;
  }

  /** The line the cursor is on. */
  get cursorLine() {
    return this.view.state.doc.lineAt(this.view.state.selection.main.head).number;
  }

  goToLine(line: number) {
    const doc = this.view.state.doc;
    const l = doc.line(Math.max(1, Math.min(line, doc.lines)));
    this.view.dispatch({ selection: { anchor: l.from, head: l.to }, effects: EditorView.scrollIntoView(l.from, { y: "center" }) });
    this.view.focus();
  }

  /** A formatting command (bold, italic, comment, section, …) on the selection; undoable. */
  runCommand(id: string, range?: { from: number; to: number }) {
    const sel = range ?? this.view.state.selection.main;
    const edit = formatCommand(id, this.text, sel.from, sel.to);
    if (!edit) return false;
    this.view.dispatch({ changes: { from: edit.from, to: edit.to, insert: edit.insert }, selection: edit.select, scrollIntoView: true });
    this.view.focus();
    return true;
  }

  /** Inserts a snippet at the cursor ("${}" marks where the cursor ends up). */
  insert(text: string) {
    const { from, to } = this.view.state.selection.main;
    snippet(text)(this.view, null, from, to);
    this.view.focus();
  }

  /** Puts a symbol at the cursor, or in place of a range; returns the text it became there. Not a
   *  snippet: those take \{ for a brace and drop the backslash. */
  insertSymbol(s: { command: string; math: boolean; text: boolean }, format: SymbolFormat, range?: { from: number; to: number }) {
    const { from, to } = range ?? this.view.state.selection.main;
    const insert = symbolText(s, format, this.text.slice(0, from), this.text.slice(to, to + 1));
    this.view.dispatch({ changes: { from, to, insert }, selection: { anchor: from + insert.length }, scrollIntoView: true });
    this.view.focus();
    return insert;
  }

  openSearch() {
    openSearchPanel(this.view);
  }

  focus() {
    this.view.focus();
  }
}
