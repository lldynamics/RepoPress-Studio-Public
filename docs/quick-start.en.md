# RepoPress Studio quick start

This guide covers writing on a Mac or a NAS, saving and recovery, Git publishing,
and optional AI. If your workspace already runs on a NAS, start with
[Write from a NAS](#write-from-a-nas).

The app keeps your work locally by default. Choose the site and actions that
fit your own repository and review each confirmation before proceeding.

## Start writing

1. Open a site workspace backed by your local Git repository, or work on a local
   draft. RepoPress supports Zola, Hugo, Astro, Jekyll, and Hexo sites.
2. Write in the Markdown editor and use the preview to review your work. Add
   images and edit article metadata as needed.
3. Watch for save or project-file warnings. Saving a draft locally and writing
   to a project file do not publish the site; publishing is a separate action.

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
2. To set up another device, expand **Connect Other Devices**. To change an
   existing configuration, expand **Connection Settings**. Pick one connection
   method. With Tailscale set up on both devices, run `tailscale serve 18461`
   on the Mac and enter the private HTTPS address it displays. An existing
   trusted HTTPS reverse proxy can also forward to `127.0.0.1:18461`. For a
   direct LAN connection, enter a hostname and port belonging to this Mac
   (for example `https://studio.local:18462`) and select a matching TLS
   identity from the Mac keychain. The client device must trust its issuer.
   For certificate-free access on your own trusted network, select **局域网 HTTP**. When a hostname resolves to multiple local addresses, the Mac prefers an active Wi-Fi or Ethernet address.
   Use the suggested Mac address (for example `http://studio.local:18463`) or
   enter this Mac’s private LAN address and a port. HTTP sends workspace
   content and credentials in plain text. Anyone able to intercept traffic
   can read or alter it. Both direct modes bind to the selected LAN address.
3. Choose **Generate Pairing Code**. After setup, this action is available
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
   Ordinary pairing sessions end when the app quits. For a personal iPad using
   either direct LAN mode, choose **记住此设备** in the paired browser and bookmark
   the address without the pairing code (or use your browser's **Add to Home Screen** / install prompt via the built-in web app manifest). Safari can reopen the five areas in a new tab. When the
   Mac app next opens the same workspace and site, it restores the listener
   using the saved address. If the page has loaded while the workbench is
   reconnecting, leave the tab open. It retries loading the workspace when
   its live connection returns. Unsaved changes in an interrupted session
   stay in the browser for comparison before saving. Keep the Mac awake and
   the app running. Use a stable hostname. HTTPS also requires the chosen Keychain
   identity and a certificate trusted by both devices. A LAN HTTPS device grant
   lasts up to one year, while a certificate-free LAN HTTP grant lasts up to 14
   days. Signing out on the iPad, clearing Safari site data, or choosing
   **Revoke Connection** on the Mac requires pairing again. Under **Connection Settings** in
   the Mac menu bar, two optional toggles let remembered LAN HTTPS devices
   auto-approve site build checks (**受信任局域网设备自动允许构建检查**) and seamless site
   switching (**受信任局域网设备自动允许切换站点**). Both are off by default and are
   disabled for plain LAN HTTP connections.
4. Open an article in the list, or create one with the button next to the
   article count. Enable **显示本地草稿** to include local-only drafts alongside
   site articles in the list and full-text search. You can also attach images to
   a local-only draft. Use the grouping menu to organize the list with no
   grouping, by folder, or by date. On a phone, use **文章列表** to return to
   the list and **详情** to open article details. Above the text, **标题**
   changes heading levels and **列表** applies bulleted, numbered or task lists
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
   resize the article list, split preview, and inspector panes. **文章大纲** jumps to a level 1–3 heading in the current text. Use
   **保存** for an immediate save. After about three seconds of inactivity, the browser
   saves your edits to the Mac. Turn off **自动保存到 Mac** in article details for manual
   saving. A changed slug requires a separate path review. Each window keeps its own
   unsaved copy, including metadata. After editing offline, reconnect and choose **对比离线修改**
   if the comparison has not already opened. Reopening the article also finds copies from
   other windows in the same browser. Select a timestamp to compare text and metadata,
   then choose **载入副本到编辑器** or **保留 Mac 版本**. A loaded copy waits for an explicit
   **保存**. The footer shows the Mac save state and flags **项目文件待写入** separately.
   Open **更多工具 → 本文版本历史** to compare a saved version before replacing this article.
   Whole-workspace recovery is in the Mac app’s **设置 → 数据与备份 → 备份与恢复**.
   In article details, **导出完整文章** downloads the current edits with the site's
   Markdown front matter. **仅导出正文** downloads the editor text exactly as written.
   In **统一搜索**, use the arrow keys and Enter to open a result. Use **加载更多** within
   Library or Reading to fetch the next page. On phones, **更多工具** groups outline, pinning, version history and offline changes under **本文**, with language and connection controls under **设备**.
   In Library, open **筛选** to choose a folder, smart collection or search mode.
5. Choose **预览** (or **并排预览** on viewports at least 900 CSS pixels wide for
   side-by-side source and preview with a draggable divider) to see the Markdown
   you are editing. The preview renders allowlisted HTML, inline (`$...$`) and
   block (`$$...$$`) math via the bundled offline KaTeX renderer, and Mermaid
   diagrams in an isolated sandboxed frame. While the preview is open, the
   paired Mac renders the text after you pause typing. Below 900 CSS pixels, **预览** switches between the source and the rendered article.
   When the desktop split would crowd the text, the inspector folds until you close split preview or reopen details. Use **保存** when you want to write the changes to the
   Mac. Save before attaching an image with the toolbar picker, opening the site
   preview, or preparing a publish. Inline article
   uploads accept PNG, JPEG, WebP, and HEIC/HEIF (transcoded to JPEG on the
   Mac) up to 6 MiB, and article bodies up to 1 MiB. The site preview returns
   an image of the first screen rendered with the current local theme. A site
   command may need approval in the Mac app. Live updates over the paired
   event stream refresh drafts, site status, AI streaming replies, and health checks automatically
   when changes occur on the Mac. The preview can show an image attached to the article before
   the image reaches the site repository.
6. Use the three-tab inspector (**文章信息**, **AI 助手**, **发布预检**) to edit
   article metadata (including publish date, authors, cover attachment, and SEO
   & social preview cards), create a linked multi-language translation draft
   (**多语言译文建稿**) with the source text and attachments ready for editing,
   insert inline article attachments or set a cover from
   **文章附图与画廊**, run streaming AI writing actions or Q&A against the
   Mac's configured AI service with a live context-token budget bar and
   filterable **提示词模板库** (applying suggested edits only after you
   confirm), or check preflight and SEO readiness before publishing. In
   **发布预检**, use the action beside an issue to focus the relevant field or
   passage. Repository issues show where to continue on the Mac.
7. To publish a local-only draft, first choose **加入当前站点**. This keeps it
   marked as a site draft. In **详情**, change its draft status and save when
   it's ready. Choose **发布这篇…**, review the target site, branch, files,
   diffs, outgoing commits, and warnings, then confirm that single article.
   If the connection drops, reopen the result for that attempt before taking
   another publishing action. The result distinguishes a push from a verified
   deployment and leaves an unconfirmed result marked as needing verification.

The navigation rail offers the same five areas as the Mac. On a phone the
tabs appear across the top. Use **返回列表** to leave a detail view. On a phone
in landscape, **文章列表** sits beside the article title when the pinned tab bar is hidden.

- In Library, choose a Mac folder or **未分类** (Unfiled). The folder and smart
  collection filters both apply to metadata searches and full-text searches.
  Editing a note keeps it in its current folder. If you reload the same browser
  tab and reconnect to the same workspace and site, reopen the note to recover
  its unfinished changes. If the Mac has a newer version, you can review it and
  save your changes as a separate note. To move several items to the
  trash, click **选择**, check their titles, then confirm **将所选资料移到回收站**.
  Open **资料回收站** to restore selected items or permanently delete their
  library copies. External source files stay on disk.
- In Reading, the feed selector includes the folders and smart views from the
  Mac. Combine **作者** (Author), **标签** (Tag) and **日期** (Date) with a
  search. Date choices include today, the last 7 days and the last 30 days
  on the Mac’s calendar. **清除筛选** clears the search and these filters
  within the selected feed, folder or view. Choose a single feed to change
  its address or remove it.
- In Images, tap **清除筛选** when a search has no matches. This clears the
  search and usage filter and returns focus to the image count for the current
  folder. Open an image and select an article under **已用于** to open it in Writing.
  When leaving an edited gallery, choose whether to save, discard, or keep
  editing. If the Mac version changed, keep the unfinished changes in the tab
  while you check the current version on the Mac.
- In Site, background updates keep the page or settings form you have open.
  While viewing the health report or release history, you can return to the
  list on a phone and stay there as the report updates.

Toolbar **搜索** starts with articles in Writing and the whole workspace in other areas. Change **搜索范围** in the dialog. Use ⌘K or Ctrl+K to open workspace search and its command palette for quick commands, articles, Library documents, and RSS items—leaving the query empty (or starting with `>`) lists available quick commands. Save a query to reuse it in this tab. **搜索其他站点** requests approval on the Mac for the current query. Use the header **任务中心** button to review recent background saves, uploads, translation drafts, and publish status updates. In Writing, **更多格式** expands the narrow toolbar, **专注模式** hides the sidebars and **在新窗口编辑** opens a separate paired editor. In article details, **编辑器显示** adjusts text size and line spacing for this browser. Article details includes Markdown export and moving a site article to the recycle bin. Open **回收站** in the list to restore it.

Mermaid blocks render in an isolated document. On the Mac, **打开可交互的站点预览** opens the running theme site in a new tab. The AI inspector supports separate conversations, model grades, streaming replies, context budget estimates, prompt templates, and article context. In the Library reader use **来源版本** to compare or restore revisions. Refresh an HTTPS source or select an updated PDF, Markdown or text file to compare its contents before saving a new revision. RSS supports OPML import and export, a playback queue and timestamped transcripts from local audio selected on the Mac. On macOS 26 or later the app uses an installed SpeechTranscriber model when available. Open the app from Finder for transcription so macOS can attribute speech recognition permission to RepoPress Studio. In Images use **失效引用** to preview replacements, or **资源与断链检查** to audit unreferenced orphaned assets and broken image or internal-link references (click any affected article to open it in Writing). In Site use **近期发布** to review failed tasks, refresh deployment status or jump to a source location when the deployment supplies one.

| Area | What you can do on a paired device |
| --- | --- |
| 写作 · Writing | Search the site's article text, tags and summaries and select a highlighted result to open its passage or metadata field. In the search box, press Return to open the first result or use the arrow keys to choose one. For repeated text in the body, use Previous and Next to move between occurrences. Preview repository images and their captions and open internal links. Use a template for a new article, create a multi-language translation draft, insert attached images or set the cover from the inline gallery helper, edit categories and review the path before saving a new slug. In 详情, save a snapshot, compare and restore versions, or preview a text replacement across selected articles before applying it. Pin several articles with **固定标签页**, or open **写作日历** to browse publication dates and recorded daily edits. |
| 资料库 · Library | Search by metadata or by full text and local semantic relevance. Preview and confirm a public HTTPS page or a PDF, Markdown or text file up to 6 MiB. Read documents and edit notes. If another device has saved a newer note, reload the Mac version or save your changes in a new note. Use **管理智能集合** to save, filter and remove rule-based collections shared with the Mac. Select a passage in an imported document and open **标注选段** to save a revision-linked note. Edit or remove an annotation, insert a quote into a selected article, or open a citing article from the backlink list. |
| 阅读 · Reading | Add a feed, change its address, refresh one or all subscriptions, or confirm removal of a feed and its local articles. Search, read and star articles. With Library enabled, **存入资料库** previews the cached article for import and checks for duplicates before you confirm. Select a passage to highlight it and add a note. The tab retains your reading position, selected passage, color and unfinished annotation. Open the original page, extract its full text, view formatted passages or send an excerpt to an article. Pick a language and engine below the article to translate it. Apple translation requires macOS 26 and installed languages. AI translation asks before sending the article to the configured service. |
| 图片 · Images | Browse and search the site's public image folders, view raster or validated static SVG previews, and import PNG, JPEG, WebP, HEIC/HEIF (transcoded to JPEG), or static SVG files (up to 6 MiB) into a listed directory via the picker or drag-and-drop. Select multiple files to import. Run **资源与断链检查** to view total asset count/size, unreferenced orphaned paths, and broken references with direct links to the affected articles. In 文章图片处理 choose an article and its attachments to edit alt text and captions, fill missing descriptions or optimize JPEG copies. From an image’s detail view choose a target article to attach the image or set it as the cover. Check several images to attach them together. The detail shows which articles use the image and remembers the target article. In the gallery editor, reorder standalone figures and edit their captions. |
| 站点 · Site | Switch between configured sites using the site switcher in the toolbar, inspect **站点体检** (health score, categorized preflight/SEO/link/media/privacy issues, and jump-to-article actions), run a repository scan or the site generator’s pre-publication checks. Read recent article publish records and open, create or save supported Markdown pages. 发布设置 manages the Git publish branch, strategy and deployment polling. 发布全部 opens the full change review on the Mac before pushing. A page save writes the project file on the Mac. Use **内容迁移** to review one WXR, RSS/Atom, JSON or Markdown export file (up to 6 MiB) and import the selected articles. **Git 冲突** shows the three versions of eligible public article conflicts. For supported Markdown, choose a side for each conflicting field and body passage, generate the result, and confirm staging on the Mac. |

On a phone, use **筛选** for article type, local drafts and grouping, and **列表工具** for the calendar and recycle bin. In focus mode the editor uses the phone width. Tap **退出专注** above the text to leave. Double-click a block in the live article preview to select its Markdown source line. Insert a PNG, JPEG, WebP, HEIC or HEIF image at the cursor by choosing, pasting or dropping the file. The Mac converts HEIC and HEIF photos to JPEG.

Closing an article preview returns to the previous reading position. On a portrait iPad mini, choose **上下对照** and drag the divider to resize the source and preview. On wider screens, **并排预览** places them side by side. The article heading shows the publication status derived from release and deployment records; the footer shows the save status. In article information, add existing or new tags and categories, or edit the publication date in the displayed device time zone.

In **图片 → 文章图片处理**, caption and alt text edits follow each attachment when you change the selection or article. When leaving, choose to save, discard or continue editing. The **站点体检** workspace search command opens the health report directly.

On phones, the RSS **阅读菜单** contains read status, library import and reading layout. Extract full text directly from a summary or use the menu for articles with a body. The **筛选** button shows the number of active feed, author, tag and date selections on narrow screens. In the site overview, open the issue count to see the corresponding repository checks. **全部体检** includes article issues, with source and severity filters.

Pairing grants access to the workspace-wide library and RSS data as well as
the active site's articles, images and pages. Give a link only to a device
you intend to use. Private articles and articles with private draft history
are excluded from Writing. To switch sites, use the Site switcher or enter the other site’s full name under 发布设置 and confirm on the Mac (or enable the trusted LAN site-switch auto-approval toggle in the Mac menu bar so remembered direct-LAN devices rebind without re-pairing). Publishing settings and whole-site publication also require Mac confirmation. The Mac controls enabled modules. Git credentials stay on the Mac. The interface follows the browser language. Use the toolbar language selector to choose English or Simplified Chinese.

## Run the writing workbench on Linux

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
   docker exec repopress-workbench /usr/local/bin/node \
     /app/Sources/RepoPressWorkbenchServer/main.mjs pair --config /config/workbench.json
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

RepoPress keeps local drafts and can save changes to project files. If another
editor or Git changes a project Markdown file, review the conflict rather than
overwriting it blindly. The conflict view lets you compare the draft and project
version, keep both, adopt the project version, or edit and save a merge.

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

## Publish with Git

1. Select your site and review the repository and article. Resolve save conflicts
   and address the preflight issues shown by the app.
2. Choose **Publish This…** to commit and push that article and its
   images, or **Publish All…** to commit and push all repository changes.
3. Review the file list before confirming. These two actions use local Git and
   do not require an API token. The Git remote may still require credentials or
   other authentication configured for your environment.
4. Check the result and deployment status. If the result is uncertain, inspect
   the remote before retrying. A Git push and a site's deployment are separate
   steps, so confirm the deployed site before assuming it is live.

## Optional AI

AI is optional. In **Settings → Application Settings → AI & Writing**, configure a
connection and choose it for the current site. Depending on the connection,
you can use a cloud API key, a local model service, or a custom gateway. Cloud API setup includes the provider, key, permission to send
data, model selection, and an explicit connection test. Local services must be
running with a model prepared in their own application.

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
