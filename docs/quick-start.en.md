# RepoPress Studio quick start

This guide covers writing on a Mac or a NAS, saving and recovery, Git publishing,
and optional AI. If your workspace already runs on a NAS, start with
[Write from a NAS](#write-from-a-nas).

The app keeps your work locally by default. Choose the site and actions that
fit your own repository and review each confirmation before proceeding.

## Start writing

1. On a new Mac workspace, drop your blog folder onto the welcome screen or
   choose a local draft to start writing. RepoPress prepares storage in the
   recommended location when you choose how to start. Use the links at the
   bottom first to choose a different location, open a workspace, restore a
   backup, or migrate older data. You can also practice publishing in a
   temporary repository. For your own site, review the detected rules before
   connecting. Replacing an existing repository requires an extra confirmation.
   RepoPress supports Zola, Hugo, Astro, Jekyll, and Hexo sites.
2. Write in the Markdown editor and use the preview to review your work. Add
   images and edit article metadata as needed.
3. Watch for save or project-file warnings. Saving a draft locally and writing
   to a project file do not publish the site; publishing is a separate action.

On the Mac, click **Aa** in the editor toolbar to adjust the font, size, line
spacing, text width, paper background, paragraph focus, or live block previews
while viewing the article. **More Editor Preferences…** opens the full settings.

Choose **More actions** → **Customize writing tools** to pin up to six formatting
tools on this Mac. Unpin an item to make space, then pick another. Move tools
up or down to change their order. Unpinned tools remain in **Insert** or
**Format**. In compact layouts, look for both menus under **More actions**.

Paste CSV or TSV data into the Mac editor to make a Markdown table. Use at
least two rows and two columns, with the headings in the first row. To turn
text into a link, select the text and paste an HTTP or HTTPS address.

Choose **Compare Side by Side** and open a second article. Turn on **Sync
Scroll** in the tab bar to scroll both articles from either pane. The Mac
pairs headings in order and uses relative positions when it cannot pair them.

In the Mac editor’s AI review bar, focus **Keyboard Review**. Press K or J to
move to the previous or next change, Y to select it, or N to deselect it.
Press ⌘Return to apply the selection or Esc to exit the review. These keys
stop controlling the review when you return to the text or chat input.

## Find and organize articles on the Mac

Focus the article list search field on the Mac or in the browser. Choose
**Categories**, **Tags**, **Exclude** or **Body** to insert `category:`, `tag:`,
`-tag:` or `body:`. Type a value, then add another filter. To switch an
unfinished prefix, click a different filter. Use quotes around a phrase.

In the Mac inspector, **Article Information** starts with status, categories,
tags, summary and cover. Expand **Publishing and Advanced Settings** for the
publication date or slug. Expand **Writing and Links** for series, review
dates and related articles. **Writing Layout** groups startup and display
options below the four presets. **Image Import for This Site** is available
in the Images toolbar and the article’s **Cover & Images** section.

On Mac, open **Writing home** from the house icon above the article list.
It also appears when no article is selected. Choose **Continue writing** to
return to your tabs and split view. Use the bookmark beside search to save
a filter, the star in the command palette to pin a command, and **Writing
presets and examples** beside the AI input to reuse instructions. You can
edit the resulting message before sending.

Press ⇧⌘K with an empty search field to see **Recent searches**. Select a query
to restore its scope and text. Control-click an entry to remove it or choose
**Clear history** to clear this site’s list. This Mac keeps up to eight searches
per workspace and site when you open results. Searches from or into private
articles are excluded.

Press ⌥⌘F and choose **Filters**. Try `body:"Swift UI" category:Engineering -tag:archive`
to find a phrase in the body, restrict results to a category and exclude a tag.
You can also search the summary, author, path or slug with `summary:`,
`author:`, `path:` and `slug:`. Prefix a word, phrase or field with a minus
sign to exclude matches.

Select articles in the list and choose **Manage tags and categories**.
Choose **Fill Empty Fields** to fill missing tags or categories while keeping
existing values. Review the changes and deselect any article you want to skip.
If another window edits the same field, refresh the preview before applying.

## Review an article before publishing

- On the Mac, expand **Related Articles** in **Article Information**. Review
  shared tags, categories and mentions, then choose **Copy Markdown Link** or
  **Open Target**. Suggestions use local publication status and site routes.
- In **Publishing Checks** on the Mac or the browser's preflight panel, look
  for unfinished notes such as `TODO: add a photo`, repeated paragraphs and
  unresolved Git conflict blocks. Select a finding to jump to the first note,
  the repeated paragraph or the opening conflict marker. Review both versions
  before removing the markers. These suggestions leave the text unchanged
  and do not block publishing.
- In site checks on the Mac, choose **Review Repeated Paragraphs…** to review
  matches in the filtered articles. Select only unwanted copies and confirm.
  Each selected paragraph must match the preceding one exactly. RepoPress
  saves a recovery version of each affected article before making changes.
- On the Mac, filter **Repository Images** and choose **Find Duplicates**.
  The scan compares file contents within that list. Choose **Show in Gallery**
  to inspect a copy and its references. The scan never deletes files.
  To point articles at one copy, choose **Use This Image for References…**
  on that image. Review the affected articles and confirm your selection.
  RepoPress saves recovery versions and updates the references it can verify.
  All original files stay on disk.
- When an article’s address changes, open site checks on the Mac. Under
  **Slug Change Resolution**, click the button showing the number of
  reference updates. Review the proposed edits before applying them.
  A permalink or a field used in the URL template can change the address
  even when the slug stays the same. Updated links keep their query strings
  and fragments. Choose **Undo Reference Updates…** to restore the original
  links and return the old URLs to review. The target keeps its new URL.
  After reopening the workspace, go to site checks for the same site and
  choose **Review Last Reference Update…**. You can undo the most recent
  batch once. If an affected article has changed or a recovery version is
  missing, the entire undo stops. Use version history to review individual
  articles when a batch is no longer available.
- JPEG compression keeps the original and uses a smaller copy only for
  single-frame JPEGs. If several articles share a source image, each gets
  its own compressed copy. Choose **Compare Compression** on a batch item
  or **Preview JPEG Compression** in the editor's image tools to compare
  the images and measured file sizes. The batch total remains an estimate.

## Practice a first publish

Choose **Practice Your First Publish** on the first-run setup screen. Edit the
sample Markdown, preview the included theme, and select **Review Git Changes**.
Check the article path and the exact staged diff. **Simulate Publish** asks for
confirmation and then creates a local Git commit in a disposable sample site.
The built-in renderer previews the theme offline, and system Git runs with a
dedicated configuration. All exercise writes stay in the temporary sample site,
which is removed automatically when its Git operation ends. **Done** returns to
the original setup choices.

When connecting your own site, look under **First Publish Setup** on the rules
screen for any known missing Git or preview dependencies and for guidance if the
repository has no `origin`. You can finish setting up the workspace and resolve
those prerequisites before trying to publish.

## Write from another device

These steps use the Mac as the host. Keep it awake while editing from another
device. A standalone NAS workspace has its own address and pairing links.
[Write from a NAS](#write-from-a-nas)

1. Click the pencil icon on the right of the Mac menu bar to see the current site
   and browser service status. Click the counts beneath the service status to
   open the device list. Choose **Open Browser Workspace** to edit in
   this Mac's browser, or **Open Mac Workspace** to use the native editor.
   A local-only service opens on an available loopback port.
   You can close the native window. To launch into the menu bar next time,
   enable **Launch in the Menu Bar Next Time** under **Settings › General
   and Appearance › Workbench Behavior**.
2. Choose how you want to connect. To change a saved setup, expand
   **Connection Settings**. You can review the options without stopping the
   service. Generating a code for another address or certificate disconnects
   current sessions.
   - **Quick Wi-Fi Pairing** uses the Mac’s local hostname and port 18463
     to generate a QR code on your own trusted network. HTTP sends workspace
     content and device credentials in plain text. Anyone able to intercept
     traffic can read or alter it. To enter an address manually, open
     **Address and Certificate** and choose **Same Wi-Fi**. Both direct modes
     bind to a local LAN address, preferring an active Wi-Fi or Ethernet interface.
   - For encrypted access on that network, select **Use a local HTTPS certificate**,
     enter the Mac’s address and port (for example `https://studio.local:18462`),
     and choose a matching keychain identity. The other device must trust the
     issuer. Choose **Generate Pairing Code**.
   - For **Write Remotely**, connect both devices to the same Tailscale network.
     The menu checks common install locations on this Mac. Choose **Copy Tailscale
     Command** and run it in Terminal. Enter the HTTPS address it displays.
     You can also forward a trusted HTTPS reverse proxy to `127.0.0.1:18461`.
     Choose **Generate Pairing Code**. Remote pairing lasts for the session.
3. After setup, **Generate Pairing Code** is available
   directly from the menu, with the QR code and **Copy Single-Use Pairing
   Link** below it. Scan the code or open the link on the device. The menu
   shows the remaining time and confirms when the device pairs successfully.
   After expiry, choose **Regenerate** to get a new code. If the Mac cannot
   start the connection, follow its **Retry Connection** or **Check
   Connection Settings** action.
   A link can pair a workspace tab that is already open. If that
   tab has a valid session, it keeps the current article and unsaved text,
   and the code stays available. The code lasts two minutes. Keep the Mac awake and the app
   running. The device list shows browsers with live connections and remembered
   devices that are offline. After pairing, open **Device Details** using the
   short ID in the browser toolbar or in **More Tools** on smaller screens.
   Use it to name the browser and match its short ID with the Mac menu.
   Credential renewal keeps the saved name and ID. If you revoke the device
   and pair again from the same browser and address, the browser can reuse its
   locally saved name with a new ID. **Revoke Connection** disconnects the selected
   browser and removes its remembered authorization if it has one.
   **Stop Browser Service** asks for confirmation before disconnecting Mac and
   remote browsers. It invalidates temporary sessions and unused pairing codes.
   Remembered devices can reconnect using the same address when you start that
   connection again.
   Ordinary pairing sessions end when the app quits. After pairing on a personal
   device using either direct LAN mode, select **Remember device** and confirm.
   Bookmark the address without the pairing code. On a phone or tablet, choose
   **Add to Home Screen** in the browser’s Share menu or main menu. If the Home
   Screen app asks to pair separately, open it and paste a fresh code there.
   When the Mac app next opens the same workspace and site, it restores the
   listener using the saved address. If the page has loaded while the workbench is
   reconnecting, leave the tab open. It retries loading the workspace when
   its live connection returns. Unsaved changes in an interrupted session
   stay in the browser for comparison before saving. Keep the Mac awake and
   the app running. Use a stable hostname. HTTPS also requires the chosen Keychain
   identity and a certificate trusted by both devices. A LAN HTTPS device grant
   lasts up to one year, while a certificate-free LAN HTTP grant lasts up to 14
   days. Signing out on the iPad, clearing Safari site data, or choosing
   **Revoke Connection** on the Mac requires pairing again. Under **Connection Settings** in
   the Mac menu bar, expand **Trusted Device Permissions**. Two optional
   toggles let remembered LAN HTTPS devices
   auto-approve site build checks (**Auto-allow trusted LAN devices to run build checks**) and seamless site
   switching (**Auto-allow trusted LAN devices to switch sites**). Both are off
   by default and available only for direct LAN HTTPS.
4. Open an article in the list, or create one with the button next to the
   article count. Enable **Show Local Drafts** to include local-only drafts alongside
   site articles in the list and full-text search. You can also attach images to
   a local-only draft. Use the grouping menu to organize the list with no
   grouping, by folder, or by date. On a phone, use **Article List** to return to
   the list and **Details** to open article details. Above the text, **Title**
   changes heading levels and **Lists** applies bulleted, numbered or task lists
   to the selected lines, alongside formatting controls for strikethrough, code
   blocks, tables, callouts, and links. Type `/`, `[[`, `@`, or ```` ``` ```` in
   the body for inline completions (formatting/snippets, internal article links
   and heading anchors, Library citations with backlink recording, and fenced
   code block languages). Paste TSV or CSV data to convert it into a Markdown
   table, or paste/drop an image into the body to upload and insert it at the
   cursor. Placing the cursor inside a Markdown table opens a contextual table
   toolbar (insert or delete rows/columns, align columns, and format), and
   `Tab` / `Shift+Tab` moves between table cells. On desktop widths, drag the
   column splitters (or focus a splitter and use the Left/Right arrow keys) to
   resize the article list, split preview, and inspector panes. **Article Outline** jumps to a level 1–3 heading in the current text. Use
   **Save** for an immediate save. After about three seconds of inactivity, the browser
   saves your edits to the Mac. Turn off **Automatically save to Mac** in article details for manual
   saving. A changed slug requires a separate path review. Each window keeps its own
   unsaved copy, including metadata. After editing offline, reconnect and choose **Compare offline edits**
   if the comparison has not already opened. Reopening the article also finds copies from
   other windows in the same browser. Select a timestamp to compare text and metadata,
   then choose **Load copy into editor** or **Keep Mac version**. A loaded copy waits for an explicit
   **Save**. The footer shows the Mac save state and flags **Project file pending** separately.
   In the Mac or NAS browser workbench, choose **Preview Merge** if the tab
   still has the common version. For each conflicting passage or field,
   choose **Keep My Changes** or **Keep Their Changes**. **Show Common
   Version** shows the original. For a passage, choose **Edit This Passage**
   to revise the selected text or clear it to delete the passage. **Previous**
   and **Next** keep your edits while the dialog is open. Canceling or
   disconnecting discards edits made in the dialog. Once all differences
   are resolved, review the combined edits, choose **Load Merged Version**,
   then save manually. If there is
   no common version or the changes cannot be located reliably, compare
   the two versions and choose which one to keep.
   Open **More tools → Article version history** to compare a saved version before replacing this article.
   Whole-workspace recovery is in the Mac app’s **Settings → Data & Backups → Backup and Restore**.
   In article details, **Export full article** downloads the current edits with the site's
   Markdown front matter. **Export body only** downloads the editor text exactly as written.
   In **Search Workspaces**, use the arrow keys and Enter to open a result. Use **Load more** within
   Library or Reading to fetch the next page. On phones, **More tools** groups outline, pinning, version history and offline changes under **Article**, with language and connection controls under **Device**.
   In Library, open **Filter** to choose a folder, smart collection or search mode.
5. Choose **Preview** (or **Split Preview** on viewports at least 900 CSS pixels wide for
   side-by-side source and preview with a draggable divider) to see the Markdown
   you are editing. The preview renders allowlisted HTML, inline (`$...$`) and
   block (`$$...$$`) math via the bundled offline KaTeX renderer, and Mermaid
   diagrams in an isolated sandboxed frame. While the preview is open, the
   paired Mac renders the text after you pause typing. Below 900 CSS pixels, **Preview** switches between the source and the rendered article.
   When the desktop split would crowd the text, the inspector folds until you close split preview or reopen details. Use **Save** when you want to write the changes to the
   Mac. Save before attaching an image with the toolbar picker, opening the site
   preview, or preparing a publish. Inline article
   uploads accept PNG, JPEG, WebP, and HEIC/HEIF (transcoded to JPEG on the
   Mac) up to 6 MiB, and article bodies up to 1 MiB. The site preview returns
   an image of the first screen rendered with the current local theme. A site
   command may need approval in the Mac app. Live updates over the paired
   event stream refresh drafts, site status, AI streaming replies, and health checks automatically
   when changes occur on the Mac. The preview can show an image attached to the article before
   the image reaches the site repository.
6. Use the three-tab inspector (**Article Information**, **AI Assistant**, **Preflight Check**) to edit
   article metadata (including publish date, authors, cover attachment, and SEO
   & social preview cards), create a linked multi-language translation draft
   (**Create Translated Draft**) with the source text and attachments ready for editing,
   insert inline article attachments or set a cover from
   **Article Images & Gallery**, run streaming AI writing actions or Q&A against the
   Mac's configured AI service with a live context-token budget bar and
   filterable **Prompt Templates** (applying suggested edits only after you
   confirm), or check preflight and SEO readiness before publishing. In
   **Preflight Check**, use the action beside an issue to focus the relevant field or
   passage. Repository issues show where to continue on the Mac.
7. To publish a local-only draft, first choose **Add to Current Site**. This keeps it
   marked as a site draft. In **Details**, change its draft status and save when
   it's ready. Choose **Publish This…**, review the target site, branch, files,
   diffs, outgoing commits, and warnings, then confirm that single article.
   If the connection drops, reopen the result for that attempt before taking
   another publishing action. The result distinguishes a push from a verified
   deployment and leaves an unconfirmed result marked as needing verification.

The navigation rail offers the same five areas as the Mac. On a phone the
tabs appear across the top. Use **Back to list** to leave a detail view. On a phone
in landscape, **Article List** sits beside the article title when the pinned tab bar is hidden.

- In Library, choose a Mac folder or **Unfiled**. The folder and smart
  collection filters both apply to metadata searches and full-text searches.
  Editing a note keeps it in its current folder. If you reload the same browser
  tab and reconnect to the same workspace and site, reopen the note to recover
  its unfinished changes. If the Mac has a newer version, you can review it and
  save your changes as a separate note. To move several items to the
  trash, click **Choose**, check their titles, then confirm **Move Selected Items to Trash**.
  Open **Library Trash** to restore selected items or permanently delete their
  library copies. External source files stay on disk.
- In Reading, the feed selector includes the folders and smart views from the
  Mac. Combine **Authors**, **Tags** and **Date** with a
  search. Date choices include today, the last 7 days and the last 30 days
  on the Mac’s calendar. **Clear Filters** clears the search and these filters
  within the selected feed, folder or view. Choose a single feed to change
  its address or remove it.
- In Images, tap **Clear Filters** when a search has no matches. This clears the
  search and usage filter and returns focus to the image count for the current
  folder. Open an image and select an article under **Used in** to open it in Writing.
  When leaving an edited gallery, choose whether to save, discard, or keep
  editing. If the Mac version changed, keep the unfinished changes in the tab
  while you check the current version on the Mac.
- In Site, background updates keep the page or settings form you have open.
  While viewing the health report or release history, you can return to the
  list on a phone and stay there as the report updates.

Toolbar **Search** starts with articles in Writing and the whole workspace in other areas. Change **Search Scope** in the dialog. Use ⇧⌘K or Ctrl+Shift+K to open workspace search and its command palette for quick commands, articles, Library documents, and RSS items—leaving the query empty (or starting with `>`) lists available quick commands. Save a query to reuse it in this tab. **Search other sites** requests approval on the Mac for the current query. Use the header **Task Center** button to review recent background saves, uploads, translation drafts, and publish status updates. In Writing, **More formats** expands the narrow toolbar, **Focus Mode** hides the sidebars and **Edit in a new window** opens a separate paired editor. In article details, **Editor appearance** adjusts text size and line spacing for this browser. Article details includes Markdown export and moving a site article to the recycle bin. Open **Recycle Bin** in the list to restore it.

Mermaid blocks render in an isolated document. On the Mac, **Open interactive site preview** opens the running theme site in a new tab. The AI inspector supports separate conversations, model grades, streaming replies, context budget estimates, prompt templates, and article context. In the Library reader use **Source versions** to compare or restore revisions. Refresh an HTTPS source or select an updated PDF, Markdown or text file to compare its contents before saving a new revision. RSS supports OPML import and export, a playback queue and timestamped transcripts from local audio selected on the Mac. On macOS 26 or later the app uses an installed SpeechTranscriber model when available. Open the app from Finder for transcription so macOS can attribute speech recognition permission to RepoPress Studio. In Images use **Broken References** to preview replacements, or **Asset & Link Audit** to audit unreferenced orphaned assets and broken image or internal-link references (click any affected article to open it in Writing). In Site use **Recent releases** to review failed tasks, refresh deployment status or jump to a source location when the deployment supplies one.

| Area | What you can do on a paired device |
| --- | --- |
| Writing | Search the site's article text, tags and summaries and select a highlighted result to open its passage or metadata field. In the search box, press Return to open the first result or use the arrow keys to choose one. For repeated text in the body, use Previous and Next to move between occurrences. Preview repository images and their captions and open internal links. Use a template for a new article, create a multi-language translation draft, insert attached images or set the cover from the inline gallery helper, edit categories and review the path before saving a new slug. In **Details**, save a snapshot, compare and restore versions, or preview a text replacement across selected articles before applying it. Pin several articles with **Pin Tab**, or open **Writing Calendar** to browse publication dates and recorded daily edits. |
| Library | Search by metadata or by full text and local semantic relevance. Preview and confirm a public HTTPS page or a PDF, Markdown or text file up to 6 MiB. Read documents and edit notes. If another device has saved a newer note, reload the Mac version or save your changes in a new note. Use **Manage smart collections** to save, filter and remove rule-based collections shared with the Mac. Select a passage in an imported document and open **Annotate passage** to save a revision-linked note. Edit or remove an annotation, insert a quote into a selected article, or open a citing article from the backlink list. |
| Reading | Add a feed, change its address, refresh one or all subscriptions, or confirm removal of a feed and its local articles. Search, read and star articles. With Library enabled, **Save to library** previews the cached article for import and checks for duplicates before you confirm. Select a passage to highlight it and add a note. The tab retains your reading position, selected passage, color and unfinished annotation. Open the original page, extract its full text, view formatted passages or send an excerpt to an article. Pick a language and engine below the article to translate it. Apple translation requires macOS 26 and installed languages. AI translation asks before sending the article to the configured service. |
| Images | Browse and search the site's public image folders, view raster or validated static SVG previews, and import PNG, JPEG, WebP, HEIC/HEIF (transcoded to JPEG), or static SVG files (up to 6 MiB) into a listed directory via the picker or drag-and-drop. Select multiple files to import. Run **Asset & Link Audit** to view total asset count/size, unreferenced orphaned paths, and broken references with direct links to the affected articles. In **Article images** choose an article and its attachments to edit alt text and captions, fill missing descriptions or optimize JPEG copies. From an image’s detail view choose a target article to attach the image or set it as the cover. Check several images to attach them together. The detail shows which articles use the image and remembers the target article. In the gallery editor, reorder standalone figures and edit their captions. |
| Site | Switch between configured sites using the site switcher in the toolbar, inspect **Site Health Check** (health score, categorized preflight/SEO/link/media/privacy issues, and jump-to-article actions), run a repository scan or the site generator’s pre-publication checks. Read recent article publish records and open, create or save supported Markdown pages. **Publishing settings** manages the Git publish branch, strategy and deployment polling. **Publish All…** opens the full change review on the Mac before pushing. A page save writes the project file on the Mac. Use **Content Migration** to review one WXR, RSS/Atom, JSON or Markdown export file (up to 6 MiB) and import the selected articles. **Git conflicts** shows the three versions of eligible public article conflicts. For supported Markdown, choose a side for each conflicting field and body passage, generate the result, and confirm staging on the Mac. |

On a phone, use **Filter** for article type, local drafts and grouping, and **List tools** for the calendar and recycle bin. In focus mode the editor uses the phone width. Tap **Exit Focus** above the text to leave. Double-click a block in the live article preview to select its Markdown source line. Insert a PNG, JPEG, WebP, HEIC or HEIF image at the cursor by choosing, pasting or dropping the file. The Mac converts HEIC and HEIF photos to JPEG.

Closing an article preview returns to the previous reading position. On a portrait iPad mini, choose **Stacked preview** and drag the divider to resize the source and preview. On wider screens, **Split Preview** places them side by side. The article heading shows the publication status derived from release and deployment records; the footer shows the save status. In article information, add existing or new tags and categories, or edit the publication date in the displayed device time zone.

In **Images → Article images**, caption and alt text edits follow each attachment when you change the selection or article. When leaving, choose to save, discard or continue editing. The **Site Health Check** workspace search command opens the health report directly.

On phones, the RSS **Reading menu** contains read status, library import and reading layout. Extract full text directly from a summary or use the menu for articles with a body. The **Filter** button shows the number of active feed, author, tag and date selections on narrow screens. In the site overview, open the issue count to see the corresponding repository checks. **Full site health** includes article issues, with source and severity filters.

Pairing grants access to the workspace-wide library and RSS data as well as
the active site's articles, images and pages. Give a link only to a device
you intend to use. Private articles and articles with private draft history
are excluded from Writing. To switch sites, use the Site switcher or enter the other site’s full name under **Publishing settings** and confirm on the Mac (or enable the trusted LAN site-switch auto-approval toggle in the Mac menu bar so remembered direct-LAN devices rebind without re-pairing). Publishing settings and whole-site publication also require Mac confirmation. The Mac controls enabled modules. Git credentials stay on the Mac. The interface follows the browser language. Use the toolbar language selector to choose English or Simplified Chinese.

### Plan and edit in the browser

With no article selected, **Writing home** shows recent edits, articles ready
to publish, copies that need review and articles untouched for over 90 days.
These groups omit private articles. If the last article can be restored, it
still opens first. Return home from below the article list, or from **List
tools** on a phone. **Continue writing** returns to your text and selection.
Expand **Reading and statistics** to load recent reading and progress. In
**Writing plan**, set a weekly target, group articles into a series and
schedule a review. Review dates appear on the calendar. A paired Mac counts
words added. Linux and NAS workbenches count lines added.

Plans, saved filters, command favorites and AI writing presets are shared
per site with the paired Mac or with other browsers on the same full Linux
or NAS workbench. Separate Mac and NAS workspaces keep separate data.
Source-only mode and older servers keep browser preferences on this device.
Recent searches stay local. Each platform shows the commands it can run.

On **Writing home**, expand **Merge local writing preferences** to review
and select the categories to import. The merge keeps existing shared entries
and preserves local copies. Set a new word target on Mac if you previously
used a line target. Other connected devices can read saved searches in
filters and text in examples. If another device saves first, reload the plan
or reopen the filter or preset before saving again.

- An empty editor shows a hint for available actions. Type `[[` to link an
  article or `@` to cite a library item. You can also drop or paste an image.
- In the full browser workbench, paste CSV or TSV data while connected to
  make a table. Use at least two rows with the same number of columns (two
  or more). To create a link, select plain text on one line and paste an
  HTTP or HTTPS address. **More formats** shows both tips on touchscreens.
- When space allows, choose **Compare Articles**, select a second article
  and turn on **Sync Scroll**. Scroll either article to move both. **By
  heading** aligns headings with the same text and level, falling back to
  relative positions. **Changes** pauses scrolling together until you close it.
- With focus in the body, use ⌘K to insert a link and ⌘/ to toggle an HTML
  comment on the selection or current line. Use ⌥⌘/ for shortcut help.
  On other keyboards use Ctrl+K, Ctrl+/, and Ctrl+Alt+/.
- Type `/h2` or `/table` to filter commands at the caret. Use the arrow keys
  to choose a command, then press Return or Tab to insert it. Esc keeps the
  text you typed. Common commands work without waiting for the server.
- Open **More formats**
  and choose **Customize writing tools** to pin up to six actions. Actions that
  do not fit remain in the menu. The browser remembers pane widths separately
  for phone, tablet and desktop layouts.
- Choose **Sources** to insert a passage from Library or Reading. Review the
  excerpt, notes and attribution first. **Organize source** lets you track
  progress and copy notes from possible duplicates without changing either
  original.
- In search, mark a command as a favorite or reuse a recent search.
  **Writing presets and examples** adds saved instructions to the AI message.
  Edit the message before sending. Check the proposed selection and the full
  diff for changes outside the selection.

### Continue writing during a network outage

1. On a trusted device, save a non-private site article while online. Choose
   **Offline writing** and then **Cache current article**. This stores the
   article body in this browser. Keep the page open while offline.

   After choosing **Remember device**, you can turn on **Automatically
   cache recently opened non-private articles** in **Offline writing**.
   The setting starts off. Choose 3, 5, 10 or 20 articles per workspace, site
   and device. The default is 5. Only clean site articles opened or saved
   online qualify. Private articles, local drafts and source-only documents
   are excluded. Choose **Keep a copy** or edit and save a copy locally to
   keep it outside the automatic limit. Reducing the limit or turning the
   setting off leaves these copies intact.
2. Open the cached article in **Offline writing** to edit it. Check for
   **Saved locally**. If the browser cannot save, copy your text before
   leaving the page. Clearing browser storage or disconnecting the pairing
   removes cached articles.
3. When back online, choose **Review after reconnecting** for each article.
   Compare your text with the server copy and resolve any pending editor
   changes. Choose **Load in editor for manual save**, then **Save**. Remove
   the cached copy only after the server confirms the save.

The task center lists pending edits, captures and reading updates. The full
Linux or NAS workbench also shows other windows editing the same non-private
site article. This notice does not lock the file and can remain for about
45 seconds after a window closes.

### Review images and publication

Use **Image presets** to set dimensions, format and quality for uploads and
gallery imports. Review the estimated sizes before importing a batch.
Re-encoding can discard animation and metadata. **Similar images on this page**
suggests candidates for visual review. In the full Linux or NAS workbench,
back up an original before replacing it with another PNG, JPEG or WebP of the
same format. Review affected articles before confirming. External references
may be missing. Repeat the review if the file or references change or if two
minutes have passed.

After correcting a field flagged by preflight, save and use **Back to preflight**
to review remaining issues. Check the grouped changes for the article or the
whole site. The receipt tracks the commit, push and deployment verification
separately. In the full Linux or NAS workbench, **Compare with verified deployment**
shows how the saved Markdown body differs from the last push on the current
branch. This comparison requires a verified deployment and excludes rendered HTML.

## Run the writing workbench on Linux

For a local desktop session on amd64 Debian or Ubuntu, open the preview
`.deb` in the system installer. Start **RepoPress Studio** from the application
menu or double-click its desktop shortcut. No terminal is needed. If your
desktop supports shortcuts, you can add one from the application menu.
The desktop launcher starts the local web app and opens a one-time link in
your default browser. It uses the last working folder or creates `RepoPress`
in Documents on first use. Minimize the launcher to keep writing. Opening the
icon again reuses the running service and opens a fresh link.

To pick a different Markdown folder or site root before starting, right-click
the icon and choose **Manage local workbench** where available. You can also
turn off the switch in the launcher, choose **选择文件夹** (Choose folder),
and turn it back on. If the browser does not open, choose **手动连接**
(Connect manually). Open the displayed address on this computer and paste the
single-use code into the page within two minutes. For an expired session, keep
the original tab and enter a new code there if the address still matches.

Closing the browser tab leaves the app running. Save your work in the browser
before turning off the switch or closing the launcher and confirming shutdown.
The local server stops even if you leave the browser open. A small helper
waits for any browser processes it adopted, then exits automatically.

The desktop package includes its own Node.js runtime. It accepts connections
only from this computer and leaves Git push disabled. Back up both the selected
folder and the `repopress-studio/workspaces` directory under your XDG data
directory (normally `~/.local/share`). For remote access, use the service below.

Run the zero-dependency standalone workbench from the source checkout on a Linux
host with Node.js 24. It supports three modes:

1. **Multi-site full workspace (recommended)**: pass `--config FILE` (see
   `Packaging/linux/workbench.example.json`) to enable Writing, Preview, Images,
   Site health, local Git single-article / full-site publishing and conflict
   resolution, Library (with `.rpnotes` v1 export/import), RSS Reading, and
   optional server-configured AI profiles, backed by built-in `node:sqlite`.
2. **Single-repository quick start**: pass `--repo DIRECTORY --data-dir DIR` to
   auto-detect Zola, Hugo, Astro, Jekyll, Hexo, or Jinfang layouts and run the
   full five-area workspace. Add `--allow-git-push` / `--allow-publish-all`
   explicitly when local Git pushing is desired.
3. **Lightweight single-directory source mode**: pass `--content DIRECTORY` to
   edit UTF-8 `.md` files directly without SQLite, Git, Media, Library, or
   Reading.

```bash
# Single-repository full workspace
node Sources/RepoPressWorkbenchServer/main.mjs --repo /srv/site --data-dir /var/lib/repopress

# Lightweight source-only mode
node Sources/RepoPressWorkbenchServer/main.mjs --content /srv/site/content/posts --site-name "My site"
```

The listener binds to `127.0.0.1:18461` by default. For remote use, forward
the same port over SSH from the computer where you will open the browser,
terminate TLS in a private HTTPS reverse proxy with `--origin https://...`, or
configure built-in direct TLS (`--tls-cert` / `--tls-key`). Production systemd
and Docker Compose templates live in `Packaging/linux/`.

```bash
ssh -N -L 127.0.0.1:18461:127.0.0.1:18461 user@linux-host
```

Open the one-time link printed by the server within two minutes. In headless
daemon mode (`--config` or `--repo ... --data-dir`), manage pairing links and
remembered devices over the `0600` Unix control socket with the `pair`,
`devices`, `revoke`, and `status` subcommands (`node Sources/RepoPressWorkbenchServer/main.mjs --help`).
Each save compares the file with the revision opened in the browser and preserves
conflicts for review rather than overwriting silently.

### Write from a NAS

1. Connect the computer, phone or tablet to the NAS's LAN. Ask the administrator
   for a fresh pairing link for **each browser**. The administrator can run the
   following command on the NAS, replacing the container name if needed.

   ```bash
   # Generic Docker image (Packaging/linux/docker-compose.yml):
   docker exec repopress-workbench /usr/local/bin/node \
     /app/Sources/RepoPressWorkbenchServer/main.mjs pair --config /config/workbench.json

   # NAS Compose template (Packaging/linux/nas/compose.yaml):
   docker exec repopress-nas node \
     Sources/RepoPressWorkbenchServer/main.mjs pair --config /config/workbench.json
   ```

2. Open the link in that browser within two minutes. If it expires, generate
   another. On a personal device, choose **Remember This Device** and bookmark
   the base address without the pairing code. Use plain HTTP only on a trusted
   LAN. It carries article text and device credentials in cleartext and disables
   Git pushes and build checks.
3. In **Writing**, create a test article, enter a line and choose **Save**.
   After the save completes, open the same article in the second browser.
   Turn off the Mac, add a line on the phone, save, then refresh and reopen
   the article. Both lines should appear. The NAS must stay on.

Site articles are Markdown files in the mounted site directory. Workspace
drafts, the library and revision history use the persistent data directory.
Back up both locations. A new NAS workspace starts with the site and data
you give it. Copy across the site you want to edit and import existing notes
from a `.rpnotes` export if needed.

## Jinfang sites

Choose the repository folder and scan it. RepoPress recognizes the Jinfang Node
engine even when the site also contains a Zola configuration. Install Node 20 or
later. In **Local Preview**, choose **Public content** or **Include drafts**.
The editor starts the site's own `engine/dev.mjs` on a loopback port. Changing
the scope restarts the preview and uses the corresponding execution authorization.

Choose **Repository → Overview → Check Site** to run `bash ./scripts/check.sh`
against the current working copy in isolation. Review the command when prompted.
The check uses the site's public build, writes to a temporary output directory,
and removes it when finished. The result includes the site's diagnostics.

## Save, resolve conflicts, and recover

With the same article open in two Mac windows, you can edit the body in one
and change the title, summary or tags in the other. Saving article information
preserves the latest body, including pending typing. If both windows change
article information, review the latest values before reapplying an older edit.

To resume writing on another paired browser, save the article and choose
**Continue writing** above the article list on the second device. Both devices
must use the same host and site. With the Mac as host, saving with ⌘S also
shares the cursor position. To return to the Mac, open the **…** menu above
the article list and choose **Resume Writing from Browser**. The position
belongs to the last eligible save. Private articles and outdated revisions
are excluded. Unsaved text stays in the original browser.

On the Mac, open version history with ⌃⌥⌘H and compare an older version with
the current article. Turn on **Partial Restore** and select the changed lines,
title, summary or tags you want to recover. When suggestions appear, you can
add missing lines with unchanged surrounding text to your selection. Review
them for passages you deliberately deleted. Selecting a line present only on
the right removes that line. Choose **Preview Partial Restore…** and confirm
after reviewing the result. A snapshot preserves the pre-restore version.

In the browser, **Mark all as read** above the reading list includes every
page matching the current filters. The same command in a feed or folder menu
applies to that feed or folder.

On Mac, check the import warnings after adding a scanned PDF. If Vision reports
a recoverable recognition error, RepoPress retries that page once at a smaller
size. Pages that still fail are omitted from search. The original PDF stays
intact, and successfully recognized pages remain searchable.

To fill gaps in an imported PDF, open **Content Quality and Versions** in the
library inspector. Choose **Source Updates and Version History** and click
**Check for missing text**. Select the pages to retry, skipping blank pages.
Choose **Recognize and preview selected pages**, expand the page numbers to
review the results, then select **Save as New Version**. RepoPress uses the
archived PDF on this Mac and keeps the previous version.

RepoPress keeps local drafts and can save changes to project files. If another
editor or Git changes a project Markdown file, review the conflict rather than
overwriting it blindly. The conflict view lets you compare the draft and project
version, keep both, adopt the project version, or edit and save a merge.

After an unexpected quit, review **Unsaved Drafts Found** on the Mac.
You can copy the text or choose **Handle Later**. If the article has changed,
restoring creates a separate copy. A discard confirmation applies only to the
version you reviewed. A failed journal write leaves the entry available for
another attempt. Very recent typing may still be missing if the app stopped
before the next journal write finished.

When quitting, follow the prompt if saving cannot complete. If the local draft
and recovery records are saved but the project write has a conflict or the
folder is unavailable, you can keep the draft and quit. If the local save
location also fails, use the offered recovery-package export and follow its
validation and exit prompts. Import that package through workspace backup
restore when you next open the app.

For a separate backup, open **Settings → Data & Backups → Backup and Restore**
and create a workspace backup. Choose a location in the system save panel. The
workspace package includes drafts, history, site and workspace configuration,
publishing history, AI conversations, referenced attachments, the library, RSS,
and activity records. It excludes Keychain and AI service credentials.

To restore, choose **Restore**, select the package, and review the preview and
replacement scope before confirming. You can also add selected articles as new
drafts. Restoring a workbench snapshot clears local Git execution authorizations;
review and re-enable any needed permissions in repository settings on that Mac.
Automatic backup is optional and initially off; the app must be running for its
schedule. A locally verified backup in a cloud folder is not proof that the
provider has finished uploading it. Check the provider's status.

Under **Backup and Restore**, expand **Recent Automatic Snapshots**.
RepoPress checks the 12 most recently modified automatic backups at the selected
location. Filter verified snapshots by content and choose **Preview and Restore…**
to compare a copy with the current workspace. Opening the preview leaves your
workspace unchanged. Open older copies and manual backups from their files.

## Publish with Git

1. Select your site and review the repository and article. Resolve save conflicts
   and address the preflight issues shown by the app.
2. Choose **Publish This…** to commit and push that article and its
   images, or **Publish All…** to commit and push all repository changes.
3. Review the changes before confirming. For an update to a published public
   article with just one modified file, a passed site build, no warnings and
   no earlier commits to push, the Mac shows a compact diff. Press ⌘↩ to
   confirm. You can switch articles and check the toolbar for push, deployment
   and article verification progress. Select the progress indicator to see
   results. Other changes keep the full review, including any required
   acknowledgements for warnings and outgoing commits. Both paths recheck
   the reviewed files before committing. Local Git requires no API token,
   though the remote may still require credentials.
4. Check the result and deployment status. If the result is uncertain, inspect
   the remote before retrying. A Git push and a site's deployment are separate
   steps, so confirm the deployed site before assuming it is live.

If a local commit exists but the push is unconfirmed, choose **Check or Push
Again…** to check the remote before deciding whether to push that commit.
For signing, Git hook, permission or disk space errors, follow the advice
shown with the original error. If the remote cannot be checked after a push,
the outcome stays unconfirmed.
If a remote publish stopped partway through, check the branch, commits and
any open PR or MR first. Publish history keeps recovery advice for recognized
failures. Opening a failed record never retries the operation automatically.

## Optional AI

On the Mac, the rewrite preview flags changes to dates, quantities, link
destinations, image paths and code. Click the notice to compare the original
and proposed values. This local comparison can miss changes. Verify important
details against your sources before applying the suggestion.

AI is optional. In an empty Mac chat, choose a cloud provider or discover
local models. For cloud services, review the destination and suggested model,
enter an API key, and authorize sending data. If remote AI is disabled,
enabling it also restores previously granted permissions. For local services,
load a model in Ollama, LM Studio, vLLM, or MLX and select it in the assistant.

Click **Check and Connect** to send a short test message without the current
article or conversation. A cloud provider may charge for this request.
Permission is saved when the check starts, even if it fails. The connection,
model, and any required key are saved after the check succeeds. Manage
permissions, storage, custom endpoints, and site connections in
**Settings → Application Settings → AI & Writing**.

Remote AI requests send the content needed for the selected task to the chosen
service after the applicable authorization. Review the connection and the
content before sending. Provider accounts, subscriptions, API usage, and local
model resources can have their own costs or limits; check the provider's terms
and your configuration. RepoPress does not establish those charges here.

AI keys default to macOS Keychain. You may explicitly choose a restricted
local file or session-only storage; changing storage does not copy keys. A
workspace backup does not include credentials, so configure them again when
needed after recovery.

Other network features, including repository operations, deployment checks,
web imports, RSS refreshes, and update checks, contact their respective
services. Optional background features can also connect while enabled.
