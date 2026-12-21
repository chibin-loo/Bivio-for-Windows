You can now chat with Claude inside Bivio. If you have an earlier version, install this one over it; your projects and settings stay.

- **The Claude panel:** click **Claude** in the toolbar. Claude can read and edit the open project, compile it and look at the pages. Its edits appear in the editor, and Ctrl+Z undoes them. Attach pictures, PDFs and text files with **Attach…**, or paste or drop them on the panel.
  - It needs an API key from the Claude Console (platform.claude.com), added in **Settings → Claude**. Use is billed to that key: a Claude.ai Pro or Max plan doesn't include it. The panel shows an estimate of what each chat has cost.
  - Nothing is sent until you send a message. Before the first one, Bivio says what goes to Anthropic and waits for your OK. Windows Credential Manager keeps the key.
- **Imported PDFs keep the original:** a project made from a PDF has the PDF in it as `original.pdf`, so you, an assistant or Claude can compare the two.
- **Assistants can see pages:** the MCP tool `get_pdf_image` shows an assistant a page, or part of one, of the build or of a PDF in the project.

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
- Lets you chat with Claude about the open document, with an API key from the Claude Console
- Lets AI assistants such as Claude work on the open document, through an MCP server set up separately

**Updates:** this version doesn't update itself. Look on the Releases page for the next one.
