Fixes for the first release. If you have 0.1.0, download this version and install it over the old one; your projects and settings stay.

- The editor, the PDF and the file list scroll. In 0.1.0 they didn't.
- The start screen has a button for opening a `.tex` file and another for a project folder.
- Résumé templates that use `\input{glyphtounicode}` and `\pdfgentounicode=1` compile with the built-in compiler.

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
- Lets AI assistants such as Claude work on the open document, through an MCP server set up separately

**Updates:** this version doesn't update itself. Look on the Releases page for the next one.
