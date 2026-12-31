#if DEBUG || SCREENSHOT_CAPTURE_BUILD
  import Foundation
  import PublishingDomainContracts

  /// Only the isolated, interactive demo receives these bundled illustrations.
  /// Keep the UI automation, missing-image and performance fixtures independent.
  struct EditorialDemo {
    let covers: [DraftAttachment]
    let diagrams: [DraftAttachment]

    init?(assets: [URL], root: URL) throws {
      guard assets.count == 14 else { return nil }
      let folder = root.appendingPathComponent("Editorial-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let captions = [
        "晨雾中的湖心岛和木船", "窗边的笔记本与咖啡", "美术馆的弧形入口", "松绿色和米色的纸页",
        "沿海岸行驶的列车", "相机和秋叶标本", "灯下的写作桌", "星空下的帐篷",
        "从文稿到网页的发布步骤", "页面的内容层次", "版本分支与合并", "图片压缩前后", "相互连接的笔记", "站点分发到多台设备",
      ]
      let items = try zip(assets, captions).map { url, description in
        let file = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: file)
        let path = "/images/notes/" + file.lastPathComponent
        return DraftAttachment(
          originalFilename: file.lastPathComponent, relativePublishPath: path,
          repositoryPath: "static" + path, altText: description, caption: description,
          byteSize: Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0),
          sourceFilePath: file.path)
      }
      covers = Array(items.prefix(8))
      diagrams = Array(items.dropFirst(8))
    }

    func configure(_ draft: inout ArticleDraft) {
      let photo = covers[0]
      let diagram = diagrams[0]
      draft.title = "湖边手记 · 把清晨写进个人网站"
      draft.slug = "morning-at-the-lake"
      draft.repositoryPath = "content/posts/2026/morning-at-the-lake.md"
      draft.categories = ["随笔"]
      draft.tags = ["摄影", "写作"]
      draft.summary = "雾散以前，湖面上只有一条木船。我用一张照片和三段笔记，记下这次清晨的散步。"
      draft.attachments = [photo, diagram]
      draft.coverAttachmentID = photo.id
      draft.bodyMarkdown = """
        天刚亮，我沿着松林走到湖边。风还没有起来，水面把远处的山折成了两半。

        ![\(photo.altText)](\(photo.relativePublishPath))

        ## 等一束光

        阳光越过树梢时，木船的边缘先亮了起来。我收起三脚架，在本子上写下当天的第一句话。

        > 留一点空白，让读者也听见水声。

        ## 从笔记到网页

        回家后，我把录音里的时间和照片对齐，留下三段文字，再为这次散步选了一张封面。

        ![\(diagram.altText)](\(diagram.relativePublishPath))

        ```toml
        title = "湖边手记 · 把清晨写进个人网站"
        draft = false
        ```

        - [x] 补上照片的替代文本
        - [ ] 在窄窗口检查阅读效果
        """
    }

    func articles(profile: UUID, now: Date) -> [ArticleDraft] {
      let stories = [
        ("窗边的写作练习", "在第一杯咖啡凉掉之前，只写一个场景。"),
        ("拱门里的光与影", "午后两点，美术馆的影子落在广场的第三道接缝上。"),
        ("纸张的颜色", "把纸页叠在一起，试着为新站点选出一组配色。"),
        ("沿海慢车", "我在最靠海的车站下了车，等下一班列车经过。"),
        ("秋天的标本册", "把沿路捡到的叶子，放进相机旁的小册子。"),
        ("夜间工作台", "关掉顶灯后，桌面只剩下一块安静的光。"),
        ("在山谷过夜", "从拉开帐篷到银河出现，山里足足安静了两个小时。"),
      ]
      let notes = [
        "我把开头拆成三个层次。先写光线，再写桌上的东西，最后才让人出场。发布时，标题、照片和正文也按这个顺序排开。",
        "照片有两个版本，一个保留空旷的前景，一个只留下弧线。我在单独的分支试排两页，选定后合回主稿。",
        "试色页里的纸纹很细。我并排放了原图和压缩后的版本，放大看折痕，再选下载更快的那张。",
        "每到一站，我就记下一个地名和一句对话。回家后，把同一段海岸线上的笔记连起来，做成能点开的旅行索引。",
        "我把标本册放上个人网站，又在手机和平板上各翻了一遍，检查每片叶子的边缘有没有被截掉。",
        "把屏幕调暗，再读一遍白天写的段落。句子短下来，远处的钟声也就听得见了。",
        "帐篷外是冷的，手电筒照着的那一页却很暖。我写下几颗星的位置，然后关掉了灯。",
      ]
      return stories.enumerated().map { offset, story in
        let photo = covers[offset + 1]
        let pictures = [photo] + Array(diagrams.dropFirst(offset + 1).prefix(1))
        let date = now.addingTimeInterval(-86_400 * Double(offset + 1))
        return ArticleDraft(
          siteProfileID: profile, title: story.0, date: date, slug: "field-notes-\(offset + 1)",
          draft: true, summary: story.1, coverAttachmentID: photo.id,
          bodyMarkdown: ([
            story.1, "![\(photo.altText)](\(photo.relativePublishPath))", notes[offset],
          ] + pictures.dropFirst().map { "![\($0.altText)](\($0.relativePublishPath))" })
          .joined(separator: "\n\n"),
          attachments: pictures, status: .draft, createdAt: date, updatedAt: date)
      }
    }
  }
#endif
