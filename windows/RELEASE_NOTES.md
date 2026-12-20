Bivio can now turn a PDF into an editable LaTeX project. If you have an earlier version, install this one over it; your projects and settings stay.

- **Import a PDF as LaTeX:** choose **Open… → PDF as LaTeX Project…**, or right-click a PDF and choose **Open with** → Bivio. Bivio makes a new project with the text, headings, lists, tables, math and pictures it finds. Your PDF is only read, and nothing is uploaded.
  - A PDF does not contain its LaTeX, so the result is a reconstruction. Compare it with the original, above all the math and the tables. It works best with PDFs that were made with LaTeX.
  - Drawings come back as TikZ pictures, and the new project compiles without an internet connection unless the PDF used a font Bivio doesn't include. In that case, the Packages panel offers to install the font.
  - Scanned pages without selectable text are not recognized.
- **Fixed:** when another program had just changed the open file, text typed at that moment could be replaced by an older version of the file.

**About Bivio for Windows**

It's a free LaTeX editor that runs on your own computer. You write on the left and see the PDF on the right. There is no account, and documents that only use the included packages compile without an internet connection.

**To install:** download the `.exe` file under **Assets** below and run it. It needs 64-bit Windows 10 or 11, and no administrator rights.

**If Windows stops it:** the installer isn't code-signed yet, so Windows doesn't recognize who made it.

- If it says "Windows protected your PC", click **More info**, then **Run anyway**.
- If Smart App Control is on, it may block the installer with no way to continue. Please wait for a signed version: turning Smart App Control off makes your PC less protected.

**What it does**

- Compiles as you type with a built-in compiler, or with TeX Live or MiKTeX if you have them
- Explains a failed compile in plain words
- Jumps from a line to its place in the PDF, and back
- Finds and installs missing packages
- Finds a symbol by name or by drawing it
- Turns a PDF into an editable LaTeX project
- Lets AI assistants such as Claude work on the open document, through an MCP server set up separately

**Updates:** this version doesn't update itself. Look on the Releases page for the next one.
