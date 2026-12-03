import Foundation

extension WorkbenchMCPServer {
  struct ToolSpec {
    let tool: String
    let command: String
    let description: String
    let requiresWrites: Bool
    let requiresLocalBuild: Bool
    let schema: WorkbenchHeadlessJSON
  }

  func resourceDefinitions() -> [WorkbenchHeadlessJSON] {
    var items: [WorkbenchHeadlessJSON] = [
      .object([
        "uri": .string("repopress://workspace/describe"),
        "name": .string("Workspace Overview"),
        "description": .string("Local RepoPress profiles, article count, and workspace revision."),
        "mimeType": .string("application/json"),
      ]),
      .object([
        "uri": .string("repopress://workspace/capabilities"),
        "name": .string("Headless Capabilities"),
        "description": .string("Enabled commands and permission status for this server."),
        "mimeType": .string("application/json"),
      ]),
    ]
    for profile in discoveredSiteProfiles() {
      items.append(
        .object([
          "uri": .string("repopress://site/\(profile.id)/rules"),
          "name": .string("Site Rules: \(profile.name)"),
          "description": .string(
            "SSG engine, slug/path templates, and writing style rules for \(profile.name)."
          ),
          "mimeType": .string("application/json"),
        ]))
    }
    return items
  }

  func resolveResourceRequest(
    uri: String
  ) -> (command: String, arguments: [String: WorkbenchHeadlessJSON])? {
    switch uri {
    case "repopress://workspace/describe":
      return ("workspace.describe", [:])
    case "repopress://workspace/capabilities":
      return ("capabilities", [:])
    default:
      let prefix = "repopress://site/"
      let suffix = "/rules"
      guard uri.hasPrefix(prefix), uri.hasSuffix(suffix) else { return nil }
      let start = uri.index(uri.startIndex, offsetBy: prefix.count)
      let end = uri.index(uri.endIndex, offsetBy: -suffix.count)
      guard start < end else { return nil }
      let rawID = String(uri[start..<end])
      guard UUID(uuidString: rawID) != nil else { return nil }
      return ("site.rules", ["profileID": .string(rawID)])
    }
  }

  func toolDefinitions() -> [WorkbenchHeadlessJSON] {
    allToolSpecs()
      .filter {
        headlessService.isCommandAvailable($0.command)
          && (allowsWrites || !$0.requiresWrites) && (allowsLocalBuild || !$0.requiresLocalBuild)
      }
      .map { spec in
        .object([
          "name": .string(spec.tool),
          "description": .string(spec.description),
          "inputSchema": spec.schema,
        ])
      }
  }

  func resolveCommandName(forTool rawName: String) -> String? {
    if WorkbenchHeadlessService.commandNames.contains(rawName) {
      return headlessService.isCommandAvailable(rawName) ? rawName : nil
    }
    return allToolSpecs().first {
      $0.tool == rawName && headlessService.isCommandAvailable($0.command)
    }?.command
  }

  private func discoveredSiteProfiles() -> [(id: String, name: String)] {
    let request: Data
    do {
      request = try encodeJSON(
        .object([
          "version": .number(1),
          "id": .string("mcp-profiles"),
          "command": .string("workspace.describe"),
          "arguments": .object([:]),
        ]))
    } catch {
      return []
    }
    let response = headlessService.respond(to: request)
    let decoded: WorkbenchHeadlessJSON
    do {
      decoded = try JSONDecoder().decode(WorkbenchHeadlessJSON.self, from: response)
    } catch {
      return []
    }
    guard case .object(let envelope) = decoded,
      envelope["ok"] == .bool(true),
      case .object(let result) = envelope["result"],
      case .array(let profiles) = result["profiles"]
    else { return [] }
    return profiles.compactMap { entry in
      guard case .object(let dict) = entry,
        case .string(let id) = dict["id"],
        case .string(let name) = dict["name"]
      else { return nil }
      return (id, name)
    }
  }

  private func editableMetadataSchemaProperties(includeBody: Bool) -> [String:
    WorkbenchHeadlessJSON]
  {
    var props: [String: WorkbenchHeadlessJSON] = [
      "title": stringProp("Draft title."),
      "summary": stringProp("Optional summary."),
      "slug": stringProp("Optional slug."),
      "tags": stringArrayProp("Optional tag list."),
      "categories": stringArrayProp("Optional category list."),
      "authors": stringArrayProp("Optional author list."),
      "aliases": stringArrayProp("Optional redirect alias paths (for example /old/post/)."),
      "date": stringProp("Optional ISO-8601 publication timestamp."),
      "isDraft": boolProp("Whether the article remains marked as draft."),
      "targetWordCount": intProp("Optional writing goal (0 clears, or 1..1000000)."),
      "coverAttachmentID": stringProp(
        "Optional attachment UUID on this draft (empty string clears)."),
    ]
    if includeBody {
      props["bodyMarkdown"] = stringProp("Markdown body.")
    }
    return props
  }

  private func allToolSpecs() -> [ToolSpec] {
    var createProps = editableMetadataSchemaProperties(includeBody: true)
    createProps["draftID"] = stringProp("Caller-generated UUID.")
    createProps["profileID"] = stringProp("Target site profile UUID.")
    createProps["expectedWorkspaceRevision"] = stringProp("Current workspaceRevision token.")
    createProps["general"] = boolProp("Create as general draft.")

    var updateProps = editableMetadataSchemaProperties(includeBody: true)
    updateProps["draftID"] = stringProp("Draft UUID.")
    updateProps["expectedWorkspaceRevision"] = stringProp("Current workspaceRevision token.")
    updateProps["expectedRevision"] = stringProp("Current draft revision token.")

    var batchItemProps = editableMetadataSchemaProperties(includeBody: false)
    batchItemProps["draftID"] = stringProp("Draft UUID.")
    batchItemProps["expectedRevision"] = stringProp("Current draft revision token.")

    let taxonomyTargetSchema = objectSchema(
      properties: [
        "draftID": stringProp("Draft UUID."),
        "expectedRevision": stringProp("Current draft revision token."),
      ],
      required: ["draftID", "expectedRevision"]
    )
    let taxonomyRuleSchema = objectSchema(
      properties: [
        "drafts": arrayProp(of: taxonomyTargetSchema, description: "Target drafts (1-50)."),
        "field": stringProp("One of: tags, categories."),
        "operation": stringProp("One of: add, remove, rename."),
        "value": stringProp("Tag or category value to add, remove, or rename from."),
        "destination": stringProp("Replacement value when operation is rename."),
      ],
      required: ["drafts", "field", "operation", "value"]
    )

    return [
      ToolSpec(
        tool: "repopress_capabilities", command: "capabilities",
        description: "List supported local commands and enabled permission flags.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(properties: [:], required: [])
      ),
      ToolSpec(
        tool: "repopress_workspace_describe", command: "workspace.describe",
        description: "Describe configured site profiles, total draft count, and workspaceRevision.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(properties: [:], required: [])
      ),
      ToolSpec(
        tool: "repopress_site_rules", command: "site.rules",
        description:
          "Read SSG engine kind, path/slug patterns, and writing style terminology rules.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["profileID": stringProp("Site profile UUID.")],
          required: ["profileID"]
        )
      ),
      ToolSpec(
        tool: "repopress_articles_list", command: "articles.list",
        description: "List or search saved drafts by profileID or keyword without full bodies.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "profileID": stringProp("Optional site profile UUID."),
            "search": stringProp("Optional keyword filter across title and body."),
            "limit": intProp("Page size (1-100)."),
            "offset": intProp("Pagination offset."),
          ],
          required: []
        )
      ),
      ToolSpec(
        tool: "repopress_articles_get", command: "articles.get",
        description: "Read one saved draft including bodyMarkdown, metadata, and revision token.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["draftID": stringProp("Draft UUID.")],
          required: ["draftID"]
        )
      ),
      ToolSpec(
        tool: "repopress_publish_preflight", command: "publish.preflight",
        description: "Run local content and internal-link preflight checks on a draft.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["draftID": stringProp("Draft UUID.")],
          required: ["draftID"]
        )
      ),
      ToolSpec(
        tool: "repopress_publish_build_check", command: "publish.build_check",
        description:
          "Run local SSG build check inside an isolated temporary snapshot (--allow-local-build).",
        requiresWrites: false, requiresLocalBuild: true,
        schema: objectSchema(
          properties: [
            "profileID": stringProp("Site profile UUID."),
            "draftIDs": stringArrayProp(
              "Optional draft UUIDs to overlay in the isolated build copy."),
          ],
          required: ["profileID"]
        )
      ),
      ToolSpec(
        tool: "repopress_rss_feeds", command: "rss.feeds",
        description: "List locally cached RSS subscriptions without network refresh.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(properties: [:], required: [])
      ),
      ToolSpec(
        tool: "repopress_rss_articles", command: "rss.articles",
        description: "Search or list locally cached RSS articles without marking them read.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "feedID": stringProp("Optional feed UUID."),
            "search": stringProp("Optional keyword query."),
            "unreadOnly": boolProp("Only return unread entries."),
            "limit": intProp("Page size (1-100)."),
            "offset": intProp("Pagination offset."),
          ],
          required: []
        )
      ),
      ToolSpec(
        tool: "repopress_rss_get", command: "rss.get",
        description: "Read one locally cached RSS article and any extracted fullText.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["articleID": stringProp("RSS article identifier.")],
          required: ["articleID"]
        )
      ),
      ToolSpec(
        tool: "repopress_knowledge_search", command: "knowledge.search",
        description: "Search local Knowledge Library chunks using read-only lexical index.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "query": stringProp("Search query text."),
            "limit": intProp("Maximum results (1-50)."),
            "onlyRemoteAIAllowed": boolProp("Restrict to documents marked remote-AI allowed."),
          ],
          required: ["query"]
        )
      ),
      ToolSpec(
        tool: "repopress_knowledge_get", command: "knowledge.get",
        description: "Read a Knowledge Library document's metadata and normalized text.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["documentID": stringProp("Knowledge document UUID.")],
          required: ["documentID"]
        )
      ),
      ToolSpec(
        tool: "repopress_notes_list", command: "notes.list",
        description: "List or search local Knowledge Notes.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "search": stringProp("Optional keyword across title, tags, and markdown."),
            "includeArchived": boolProp("Include archived notes."),
            "limit": intProp("Page size (1-100)."),
            "offset": intProp("Pagination offset."),
          ],
          required: []
        )
      ),
      ToolSpec(
        tool: "repopress_notes_get", command: "notes.get",
        description: "Read one local Knowledge Note including Markdown body and attachments.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["noteID": stringProp("Knowledge note UUID.")],
          required: ["noteID"]
        )
      ),
      ToolSpec(
        tool: "repopress_site_health", command: "site.health",
        description: "Compute local content health score, stale/orphan counts, and action items.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: ["profileID": stringProp("Site profile UUID.")],
          required: ["profileID"]
        )
      ),
      ToolSpec(
        tool: "repopress_site_links", command: "site.links",
        description: "Inspect local internal backlinks, outgoing links, broken links, and orphans.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "profileID": stringProp("Site profile UUID."),
            "draftID": stringProp("Optional draft UUID for single-article backlink detail."),
          ],
          required: ["profileID"]
        )
      ),
      ToolSpec(
        tool: "repopress_attachments_list", command: "attachments.list",
        description: "List managed attachments referenced by saved drafts.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "profileID": stringProp("Optional site profile UUID."),
            "draftID": stringProp("Optional draft UUID."),
            "limit": intProp("Page size (1-100)."),
            "offset": intProp("Pagination offset."),
          ],
          required: []
        )
      ),
      ToolSpec(
        tool: "repopress_translations_status", command: "translations.status",
        description: "Inspect linked multi-language translation pairs and freshness status.",
        requiresWrites: false, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "draftID": stringProp("Optional source or translated draft UUID."),
            "profileID": stringProp("Optional site profile UUID."),
          ],
          required: []
        )
      ),
      ToolSpec(
        tool: "repopress_drafts_create", command: "drafts.create",
        description:
          "Create a local draft (requires --allow-writes, workspaceRevision, and closed GUI).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: createProps,
          required: ["draftID", "profileID", "expectedWorkspaceRevision", "title"]
        )
      ),
      ToolSpec(
        tool: "repopress_drafts_update", command: "drafts.update",
        description:
          "Update a local draft (requires --allow-writes, revision tokens, and closed GUI).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: updateProps,
          required: ["draftID", "expectedWorkspaceRevision", "expectedRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_drafts_batch_update", command: "drafts.batch_update",
        description:
          "Atomically update metadata across up to 50 drafts with dryRun preview (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "dryRun": boolProp("Preview changes without writing to storage."),
            "items": arrayProp(
              of: objectSchema(
                properties: batchItemProps, required: ["draftID", "expectedRevision"]),
              description: "Per-draft metadata patches (1-50)."
            ),
            "taxonomyRule": taxonomyRuleSchema,
          ],
          required: ["expectedWorkspaceRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_attachments_import", command: "attachments.import",
        description:
          "Import, validate, and EXIF-sanitize a local image or static SVG onto a draft (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "draftID": stringProp("Target draft UUID."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "expectedRevision": stringProp("Current draft revision token."),
            "sourcePath": stringProp("Absolute local file path to a raster image or static SVG."),
            "attachmentID": stringProp("Optional caller-generated UUID."),
            "altText": stringProp("Optional accessibility alt text."),
            "caption": stringProp("Optional caption text."),
            "setAsCover": boolProp("Set imported attachment as the draft cover."),
          ],
          required: ["draftID", "expectedWorkspaceRevision", "expectedRevision", "sourcePath"]
        )
      ),
      ToolSpec(
        tool: "repopress_attachments_update", command: "attachments.update",
        description:
          "Update attachment altText, caption, or cover flag on a draft (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "draftID": stringProp("Draft UUID."),
            "attachmentID": stringProp("Attachment UUID."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "expectedRevision": stringProp("Current draft revision token."),
            "altText": stringProp("Updated alt text."),
            "caption": stringProp("Updated caption."),
            "setAsCover": boolProp("Set or unset as cover attachment."),
          ],
          required: ["draftID", "attachmentID", "expectedWorkspaceRevision", "expectedRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_attachments_remove", command: "attachments.remove",
        description: "Remove an attachment from a draft (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "draftID": stringProp("Draft UUID."),
            "attachmentID": stringProp("Attachment UUID."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "expectedRevision": stringProp("Current draft revision token."),
          ],
          required: ["draftID", "attachmentID", "expectedWorkspaceRevision", "expectedRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_translations_create", command: "translations.create",
        description:
          "Create a linked translation draft without network or Keychain access (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "sourceDraftID": stringProp("Source draft UUID."),
            "destinationDraftID": stringProp("Caller-generated UUID for the translated draft."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "expectedSourceRevision": stringProp("Current source draft revision token."),
            "targetLanguageCode": stringProp("Target language code (for example en or zh-Hans)."),
            "translatedTitle": stringProp("Translated title."),
            "translatedSummary": stringProp("Optional translated summary."),
            "translatedBodyMarkdown": stringProp("Translated Markdown body."),
            "translatedSlug": stringProp("Optional translated slug."),
            "copiesSourceText": boolProp("Scaffold from source text when true."),
          ],
          required: [
            "sourceDraftID", "destinationDraftID", "expectedWorkspaceRevision",
            "expectedSourceRevision", "targetLanguageCode",
          ]
        )
      ),
      ToolSpec(
        tool: "repopress_translations_mark_synced", command: "translations.mark_synced",
        description:
          "Refresh source content/path fingerprint baseline on an updated translation (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "draftID": stringProp("Translated draft UUID."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "expectedRevision": stringProp("Current translated draft revision token."),
          ],
          required: ["draftID", "expectedWorkspaceRevision", "expectedRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_repository_write_drafts", command: "repository.write_drafts",
        description:
          "Materialize 1-20 site drafts and attachments to the local Git worktree without committing (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "profileID": stringProp("Site profile UUID."),
            "draftIDs": stringArrayProp("Draft UUIDs to write (1-20)."),
            "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
            "dryRun": boolProp("Preview planned worktree paths without writing."),
          ],
          required: ["profileID", "draftIDs", "expectedWorkspaceRevision"]
        )
      ),
      ToolSpec(
        tool: "repopress_inbox_stage", command: "inbox.stage",
        description:
          "Stage a draft, note, or webURL into HeadlessInbox without GUI lock (--allow-writes).",
        requiresWrites: true, requiresLocalBuild: false,
        schema: objectSchema(
          properties: [
            "kind": stringProp("One of: draft, note, webURL."),
            "title": stringProp("Item title."),
            "bodyMarkdown": stringProp("Markdown content."),
            "url": stringProp("HTTP(S) URL for webURL or source link."),
            "profileID": stringProp("Optional target site profile UUID."),
            "tags": stringArrayProp("Optional tags."),
            "isPrivate": boolProp("Mark staged item as private."),
            "itemID": stringProp("Optional caller-generated UUID for idempotency."),
          ],
          required: ["kind"]
        )
      ),
    ]
  }

  private func objectSchema(
    properties: [String: WorkbenchHeadlessJSON],
    required: [String]
  ) -> WorkbenchHeadlessJSON {
    var schema: [String: WorkbenchHeadlessJSON] = [
      "type": .string("object"),
      "properties": .object(properties),
      "additionalProperties": .bool(false),
    ]
    if !required.isEmpty {
      schema["required"] = .array(required.map(WorkbenchHeadlessJSON.string))
    }
    return .object(schema)
  }

  private func stringProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("string"), "description": .string(description)])
  }

  private func intProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("integer"), "description": .string(description)])
  }

  private func boolProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("boolean"), "description": .string(description)])
  }

  private func stringArrayProp(_ description: String) -> WorkbenchHeadlessJSON {
    arrayProp(of: .object(["type": .string("string")]), description: description)
  }

  private func arrayProp(
    of items: WorkbenchHeadlessJSON,
    description: String
  ) -> WorkbenchHeadlessJSON {
    .object([
      "type": .string("array"),
      "items": items,
      "description": .string(description),
    ])
  }
}
