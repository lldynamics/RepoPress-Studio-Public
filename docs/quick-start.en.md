# RepoPress Studio quick start

This guide covers the Mac workspace, local saving and recovery, Git publishing,
and optional AI. It describes product behavior rather than release status.

The app keeps your work locally by default. Choose the site and actions that
fit your own repository and review each confirmation before proceeding.

## Start writing

1. Open a site workspace backed by your local Git repository, or work on a local
   draft. RepoPress supports Zola, Hugo, Astro, Jekyll, and Hexo sites.
2. Write in the Markdown editor and use the preview to review your work. Add
   images and edit article metadata as needed.
3. Watch for save or project-file warnings. Saving a draft locally and writing
   to a project file do not publish the site; publishing is a separate action.

### Jinfang sites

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
