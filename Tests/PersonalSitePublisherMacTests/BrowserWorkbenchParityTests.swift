import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

extension BrowserWorkbenchDraftsTests {
  func testCalendarCollectionsAnnotationsImagesMigrationAndConflictUseNativeStores() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "Parity." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: root)
      defaults.removePersistentDomain(forName: suite)
    }
    let f = try await parityFixture(at: root, defaults: defaults)
    func call(_ route: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
      try await f.session.handle(path: "/api/" + route, payload: body)
    }
    let day = WritingCalendarDate.dayKey(for: f.first.date, timeZone: .current)
    let month = try await call("calendar", ["month": String(day.prefix(7))])
    let entry = try XCTUnwrap(
      (month["days"] as? [[String: Any]])?.first { $0["day"] as? String == day })
    XCTAssertEqual((entry["changes"] as? [[String: Any]])?.first?["added"] as? Int, 4)
    XCTAssertTrue(
      (entry["articles"] as? [[String: String]])?.contains { $0["id"] == f.first.id.uuidString }
        == true)
    let groups = try await call("library/collections")
    let rule = try XCTUnwrap((groups["rules"] as? [[String: Any]])?.first?["id"] as? String)
    let saved = try await call(
      "library/collection-save", ["rules": [rule], "name": "River", "mode": "all"])
    let groupID = try XCTUnwrap((saved["collections"] as? [[String: String]])?.first?["id"])
    let docs = try await call("library/list", ["collection": groupID])
    let docID = try XCTUnwrap((docs["items"] as? [[String: String]])?.first?["id"])
    for (area, id, quote) in [
      ("library", docID, "river"), ("reading", "field-story", "blue heron"),
    ] {
      let doc = try await call(area + "/open", ["id": id])
      let source = try XCTUnwrap(doc["body"] as? String)
      var mark: [String: Any] = [
        "id": id, "version": try XCTUnwrap(doc["version"]),
        "start": (source as NSString).range(of: quote).location,
        "quote": quote, "note": "Selected on tablet", "color": "emerald",
      ]
      _ = try await call(area + "/annotation", mark)
      let result = try await call(area + "/open", ["id": id])
      XCTAssertEqual((result["annotations"] as? [[String: String]])?.first?["quote"], quote)
      mark["start"] = 0
      do {
        _ = try await call(area + "/annotation", mark)
        XCTFail("Accepted mismatched quote")
      } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 400) }
    }
    let cleared = try await call("library/collection-remove", ["id": groupID])
    XCTAssertEqual((cleared["collections"] as? [[String: String]])?.count, 0)
    let highlight = try XCTUnwrap(f.reader.highlights(for: "field-story").first)
    XCTAssertNotNil(highlight.sourceOffset)
    XCTAssertNotNil(highlight.sourceVersion)
    let media = try await call("media/list")
    let scope = try XCTUnwrap(media["scope"] as? String)
    for action in ["attach", "cover", "cover"] {
      let doc = try await call("open", ["id": f.second.id.uuidString])
      _ = try await call(
        "media/" + action,
        [
          "scope": scope, "id": f.second.id.uuidString, "version": try XCTUnwrap(doc["version"]),
          "path": "static/field.png",
        ])
    }
    let attached = try XCTUnwrap(f.store.draft(for: f.second.id))
    XCTAssertEqual(attached.attachments.count, 1)
    XCTAssertEqual(attached.coverAttachmentID, try XCTUnwrap(attached.attachments.first?.id))
    let review = try await call(
      "site/migration-preview",
      [
        "name": "articles.json",
        "data": Data(#"[{"title":"Migrated field notes","body":"From the export"}]"#.utf8)
          .base64EncodedString(),
      ])
    let selected = try XCTUnwrap((review["items"] as? [[String: Any]])?.first?["id"] as? String)
    _ = try await call(
      "site/migration-confirm", ["ticket": try XCTUnwrap(review["ticket"]), "ids": [selected]])
    XCTAssertTrue(f.store.drafts.contains { $0.title == "Migrated field notes" })
    let conflicts = try await call("site/conflicts")
    XCTAssertEqual(conflicts["paths"] as? [String], ["content/field.md"])
    let opened = try await call("site/conflict-open", ["path": "content/field.md"])
    XCTAssertEqual(opened["base"] as? String, "Common baseline")
    let file = root.appendingPathComponent("site/content/field.md")
    try Data("New edit on the Mac".utf8).write(to: file)
    do {
      _ = try await call(
        "site/conflict-resolve",
        [
          "path": "content/field.md", "version": try XCTUnwrap(opened["version"]),
          "text": "Stale resolution",
        ])
      XCTFail("Stale conflict overwrote a newer edit")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "New edit on the Mac")
    let fresh = try await call("site/conflict-open", ["path": "content/field.md"])
    _ = try await call(
      "site/conflict-resolve",
      [
        "path": "content/field.md", "version": try XCTUnwrap(fresh["version"]),
        "text": "Reviewed merge",
      ])
    let resolved = try await call("site/conflicts")
    XCTAssertEqual(resolved["paths"] as? [String], [])
    XCTAssertEqual(
      try String(contentsOf: root.appendingPathComponent("site/content/field.md"), encoding: .utf8),
      "Reviewed merge")
  }
}

extension BrowserWorkbenchDraftsTests {
  func testTenWorkflowsThroughPairedWebKitControls() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "BrowserControls." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: root)
      defaults.removePersistentDomain(forName: suite)
    }
    let fixture = try await parityFixture(at: root, defaults: defaults)
    let server = BrowserWorkbenchServer(defaults: defaults)
    try await server.start(remoteOrigin: nil) { route, body in
      try await fixture.session.handle(path: route, payload: body)
    }
    defer { server.stop() }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1133, height: 744), configuration: config)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1600, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    _ = try await page.evaluateJavaScript(
      #"""
      const q = s => document.querySelector(s);
      const named = (text, sel='button') => [...document.querySelectorAll(sel)].find(e => e.textContent.trim() === text);
      const wait = async (test, label) => {
        const end=Date.now()+9000; while(Date.now()<end) { if(test()) return; await new Promise(r=>setTimeout(r,40)); }
        throw Error(label + ' / ' + q('#notice').textContent + ' / ' + document.body.innerText.slice(-420));
      };
      const choose = (select,id) => {select.value=id;select.dispatchEvent(new Event('change',{bubbles:true}));};
      const click = async label => { await wait(()=>named(label) && !named(label).disabled && !q('#area-panel .area-content')?.inert,label); named(label).click(); };
      const nav = async (area,label) => { q('#'+area+'-nav').click(); await wait(()=>named(label) && !q('#area-panel .area-content')?.inert,label); };
      const openRow = async id => {await wait(()=>q('[data-document="'+id+'"]') && !q('#area-panel .area-content')?.inert,'document');q('[data-document="'+id+'"]').click();};
      const annotate = async (term,summary) => {
        await wait(()=>q('.area-reading-text')?.textContent.includes(term) && !q('#area-panel .area-content')?.inert,'article body');
        const pre = q('.area-reading-text'), text = pre.firstChild;
        const range=document.createRange(); const start=text.textContent.indexOf(term);
        range.setStart(text,start);range.setEnd(text,start+term.length);
        const selected=getSelection();selected.removeAllRanges();selected.addRange(range);
        pre.dispatchEvent(new Event('pointerup')); named(summary,'summary').click();
        q('.area-detail details textarea').value='Tablet annotation'; await click('保存选段标注');
        await wait(()=>q('.area-detail mark')?.textContent===term,'paint '+term);
      };
      window.confirm=()=>true;
      true
      """#)
    func step(_ label: String, _ script: String) async throws {
      do {
        _ = try await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
      } catch {
        XCTFail(label + " · " + String(describing: error))
        throw error
      }
    }
    try await step(
      "Pins and recovery",
      #"""
      const filter=q('#article-filter');
      if(q('[data-filter-scope=published]').hidden || q('option[value=pendingChanges]').hidden)throw Error('missing Mac filters');
      choose(filter,'pendingChanges');
      await wait(()=>!q('#refresh').disabled && q('#more-filters').textContent==='待发布变更','desktop review');
      if(!q('#drafts').textContent.includes('海边手记'))throw Error('pending article missing');
      choose(filter,'all');
      q('#drafts button').click(); await wait(()=>q('#article-title').textContent==='河岸手记','first');q('#pin-article').click();
      if (!q('#autosave-mac').checked) throw Error('Automatic saving should be on by default');
      q('#autosave-mac').click();
      q('#body').value='Unsaved';q('#body').dispatchEvent(new Event('input'));
      q('#body').setSelectionRange(2,5);
      q('#drafts li:nth-child(2) button').click();await wait(()=>q('#article-title').textContent==='海边手记','second');
      if(q('#pinned-tabs').children.length!==2)throw Error('unpinned active tab not tracked');
      q('#compare-article').click();
      await wait(()=>q('#compare-dialog').open && q('#compare-results button'),'compare list');
      q('#compare-results button').click();
      await wait(()=>!q('#comparison').hidden && !q('#compare-swap').disabled,'comparison');
      if(!q('#notice').hidden)throw Error('comparison still loading');
      if(!q('#compare-body').readOnly || !q('#compare-body').value.includes('River notes'))throw Error('saved reference');
      if (!q('#pinned-tabs [data-dirty=true]')) throw Error('missing unsaved tab indicator');
      if (!q('#save-time').dateTime || q('#save-time').hidden) throw Error('missing save timestamp');
      q('#compare-diff').click();
      if (q('#compare-changes').hidden || !q('#compare-changes .removed') || !q('#compare-changes .added'))
        throw Error('missing highlighted changes');
      q('#compare-diff').click();
      q('#compare-sync').click();
      if(q('#compare-sync').getAttribute('aria-pressed')!=='true')throw Error('sync');
      q('#compare-chapters').click();
      if (q('#compare-chapters').getAttribute('aria-pressed')!=='true') throw Error('heading sync');
      q('#compare-refresh').click();
      await wait(()=>!q('#refresh').disabled && q('#compare-body').value.includes('River notes'),'refresh reference');
      """#)
    for width in [768, 1133] {
      window.setContentSize(NSSize(width: width, height: 744))
      let orientation = width < 900 ? "horizontal" : "vertical"
      try await page.waitForWorkbench(
        """
        innerWidth===\(width) && document.documentElement.scrollWidth<=innerWidth &&
        q('#editorSplitter').getAttribute('aria-orientation')==='\(orientation)' &&
        !q('#comparison').hidden && !q('#compare-swap').disabled
        """)
    }
    try await step(
      "Comparison close and tab selection",
      #"""
      q('#compare-close').click();
      if(!q('#comparison').hidden || q('#compare-body').value)throw Error('reference retained');
      q('#pin-article').click();
      await wait(()=>q('#pinned-tabs').children.length===2,'two pins');q('#pinned-tabs button').click();
      await wait(()=>q('#body').value==='Unsaved','restored');
      if(q('#body').selectionStart!==2 || q('#body').selectionEnd!==5)throw Error('lost tab selection');
      q('#pinned-tabs [aria-current]').dispatchEvent(new KeyboardEvent('keydown',{key:'Delete',bubbles:true}));
      await wait(()=>!q('#refresh').disabled,'close action finished');
      if(q('#body').value!=='Unsaved' || q('#pinned-tabs').children.length!==2 || !q('#notice').textContent.includes('保存'))throw Error('dirty tab closed');
      const otherTab=q('#pinned-tabs .pinned-tab:not([aria-current])');
      otherTab.dispatchEvent(new KeyboardEvent('keydown',{key:'Delete',bubbles:true}));
      await wait(()=>!q('#reopen-tab').hidden && !q('#reopen-tab').disabled,'reopen available');
      q('#reopen-tab').click();
      await wait(()=>q('#article-title').textContent==='海边手记' && !q('#refresh').disabled,'reopened tab');
      q('#pinned-tabs .pinned-tab:not([aria-current])').click();
      await wait(()=>q('#body').value==='Unsaved' && !q('#refresh').disabled,'return with edits');
      q('#compact-heading').click();
      if(q('#document-meta').getClientRects().length)throw Error('compact heading');
      q('#compact-heading').click();
      q('#show-calendar').click();await wait(()=>q('#calendar-dialog').open,'calendar');
      await wait(()=>q('#calendar-day').textContent.includes('新增 4'),'day activity');q('#calendar-dialog').close();
      """#)
    try await step(
      "Library collections and annotation",
      #"""
      await nav('library','管理智能集合'); await click('管理智能集合');
      await wait(()=>named('保存集合') && !q('#area-panel .area-content')?.inert,'builder');
      q('.area-detail input:not([type=checkbox])').value='River';q('.area-detail fieldset input').checked=true;
      await click('保存集合');await wait(()=>[...q('select[aria-label="筛选智能集合"]').options].some(o=>o.text==='River'),'saved collection');
      await wait(()=>q('[data-document]') && !q('#area-panel .area-content')?.inert,'library row');await openRow(q('[data-document]').dataset.document);
      await annotate('river','标注选段');
      """#)
    try await step(
      "RSS highlight and translation control",
      #"""
      await nav('reading','刷新订阅');await openRow('field-story');await annotate('blue heron','高亮与批注');
      await click('翻译正文');
      await wait(()=>!q('#area-panel .area-content')?.inert && (named('已翻译') || q('#notice').textContent.includes('语言') || q('#notice').textContent.includes('翻译')),'translation response');
      """#)
    try await step(
      "Image attachment and cover",
      #"""
      await nav('images','文章图片处理');await wait(()=>q('[data-path="static/field.png"]'),'image');q('[data-path="static/field.png"]').click();
      const picker=()=>q('select[aria-label="目标文章"]');await wait(()=>picker()?.options.length>1,'target articles');
      const id=[...picker().options].find(o=>o.text==='海边手记').value;choose(picker(),id);await click('加入文章');
      await wait(()=>q('#notice').textContent.includes('附件中') && picker()?.value===id && !q('#area-panel .area-content')?.inert,'attached');choose(picker(),id);await click('设为文章封面');
      await wait(()=>q('#notice').textContent.includes('已设为'),'cover');
      const reference = [...q('[data-media=detail]').querySelectorAll('button')].find(b=>b.textContent==='海边手记');
      reference.click();
      await wait(()=>document.body.dataset.area==='writing' && q('#article-title').textContent==='海边手记','open referencing article');
      """#)
    try await step(
      "Attachment caption recovery, discard, and save",
      #"""
      const openCaptions = async () => {
        await nav('images','文章图片处理');await click('文章图片处理');
        await wait(()=>q('select[aria-label="选择含图片的文章"]'),'attachment picker');
        const picker=q('select[aria-label="选择含图片的文章"]');
        choose(picker,[...picker.options].find(option=>option.text==='海边手记').value);
        const form=q('[data-media=detail] .area-form');
        const check=form.querySelector('input[type=checkbox]');check.click();
        return {check, caption:form.querySelectorAll('input:not([type=checkbox])')[1]};
      };
      const enter=(input,value)=>{input.value=value;input.dispatchEvent(new Event('input',{bubbles:true}));};
      const leave=async(label)=>{
        q('#site-nav').click();
        await wait(()=>q('dialog[open] button'),'leave dialog '+label);
        [...q('dialog[open]').querySelectorAll('button')].find(b=>b.textContent===label).click();
        await wait(()=>!q('dialog[aria-label="图片说明尚未保存"]'),'closed dialog '+label);
      };
      let {check,caption}=await openCaptions();
      const saved=caption.value;
      enter(caption,'待确认的图注');check.click();check.click();
      if(caption.value!=='待确认的图注')throw Error('Caption lost after toggling selection');
      await leave('继续编辑');
      if(document.body.dataset.area!=='images'||caption.value!=='待确认的图注')throw Error('Caption lost after continuing');
      await leave('放弃修改');await wait(()=>document.body.dataset.area==='site','discard and leave');
      ({check,caption}=await openCaptions());
      if(caption.value!==saved)throw Error('Discard changed original caption');
      enter(caption,'验收后的图注');await leave('保存并离开');
      await wait(()=>document.body.dataset.area==='site','save and leave');
      ({caption}=await openCaptions());
      if(caption.value!=='验收后的图注')throw Error('Caption was not saved');
      """#)
    try await step(
      "Migration and Git",
      #"""
      await nav('site','内容迁移');await click('内容迁移');
      const f=q('.area-detail input[type=file]'), transfer=new DataTransfer();
      transfer.items.add(new File(['[{"title":"Migrated field notes","body":"Export body"}]'],'blog.json',{type:'application/json'}));
      f.files=transfer.files;f.dispatchEvent(new Event('change'));await click('导入所选文章');
      await wait(()=>q('.area-detail').textContent.includes('已新增 1 篇'),'imported');
      await click('Git 冲突');await click('content/field.md');await wait(()=>named('共同基线','summary'),'three sides');
      named('本地版本','summary').click();await click('采用本地版本');await click('暂存解决结果');
      await wait(()=>q('.area-detail').textContent.includes('没有可在浏览器解决'),'resolved');
      """#)
    XCTAssertEqual(fixture.store.draft(for: fixture.second.id)?.attachments.count, 1)
    XCTAssertNotNil(fixture.store.draft(for: fixture.second.id)?.coverAttachmentID)
    XCTAssertEqual(fixture.reader.highlights(for: "field-story").count, 1)
    XCTAssertTrue(fixture.store.drafts.contains { $0.title == "Migrated field notes" })
    try await step(
      "Local draft visibility survives reload in the same paired tab",
      #"""
      q('#writing-nav').click();
      await wait(()=>document.body.dataset.area==='writing' && !q('#new').disabled,'writing');
      if(q('#includeLocalToggle').checked)throw Error('unexpected local drafts');
      q('#new').click();
      if(!q('#new-dialog').open || q('#new-local-option').hidden)throw Error('local draft unavailable');
      q('#new-title').value='Local field notes';q('#new-local').click();q('#new-form').requestSubmit();
      await wait(()=>q('#article-title').textContent==='Local field notes' && !q('#refresh').disabled,'local draft');
      if(!q('#includeLocalToggle').checked || q('#transfer-draft').hidden)throw Error('local controls');
      window.beforeLocalReload=true;
      """#)
    page.reload()
    try await page.waitForWorkbench(
      """
      !window.beforeLocalReload && document.querySelector('#includeLocalToggle')?.checked &&
      document.querySelector('#article-title')?.textContent==='Local field notes' &&
      document.querySelector('#drafts [aria-current]')?.textContent.includes('Local field notes')
      """)
  }
}

extension BrowserWorkbenchDraftsTests {
  func testTwelveWorkflowsThroughPairedTabletBrowser() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "TabletAcceptance." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: root)
      defaults.removePersistentDomain(forName: suite)
    }
    let f = try await parityFixture(at: root, defaults: defaults, extended: true)
    let server = BrowserWorkbenchServer(defaults: defaults)
    try await server.start(remoteOrigin: nil) { path, data in
      try await f.session.handle(path: path, payload: data)
    }
    defer { server.stop() }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 744, height: 940), configuration: config)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1600, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    _ = try await page.evaluateJavaScript(
      #"""
      const q=s=>document.querySelector(s), all=s=>Array.from(document.querySelectorAll(s));
      const by=(s,name)=>all(s).find(e=>e.textContent.trim()===name);
      const wait=async(test,label)=>{const end=Date.now()+6500;while(Date.now()<end){if(test())return;await new Promise(r=>setTimeout(r,35));}
        throw Error(label+' / '+q('#notice').textContent+' / '+document.body.innerText.slice(-500));};
      const idle=()=>!q('#area-panel .area-content')?.inert;
      const click=async(s)=>{await wait(()=>q(s)&&!q(s).disabled&&idle(),s);q(s).click();};
      const named=async(name,tag='button')=>{await wait(()=>by(tag,name)&&!by(tag,name).disabled&&idle(),name);by(tag,name).click();};
      const nav=async(area)=>{await click('#'+area+'-nav');await wait(()=>document.body.dataset.area===area&&idle(),area);};
      const fill=(el,value)=>{el.value=value;el.dispatchEvent(new Event('input',{bubbles:true}));};
      const choose=(el,value)=>{el.value=value;el.dispatchEvent(new Event('change',{bubbles:true}));};
      const selectLast=(term)=>{const el=q('.area-reading-text'), n=el.firstChild,r=document.createRange(),start=n.textContent.lastIndexOf(term);
        r.setStart(n,start);r.setEnd(n,start+term.length);getSelection().removeAllRanges();getSelection().addRange(r);el.dispatchEvent(new Event('pointerup'));return start;};
      window.confirm=()=>true;
      true
      """#)
    let listing = try await f.session.handle(path: "/api/list", payload: [:])
    let route = try XCTUnwrap(
      (listing["drafts"] as? [[String: Any]])?.first {
        $0["id"] as? String == f.second.id.uuidString
      }?["route"] as? String)
    func step(_ name: String, _ code: String) async throws {
      do {
        _ = try await page.callAsyncJavaScript(
          code,
          arguments: [
            "first": f.first.id.uuidString, "second": f.second.id.uuidString, "route": route,
          ], in: nil, contentWorld: .page)
        print("Browser acceptance passed · " + name)
      } catch {
        XCTFail(
          name + " · " + String(describing: error) + " · "
            + (f.store.persistenceStatus.siteDraftFileSaveFailureSummary ?? "") + " · "
            + (f.store.persistenceStatus.lastSaveError ?? ""))
        throw error
      }
    }
    try await step(
      "01 + 04 · annotation, exact position and navigation",
      #"""
      await nav('reading'); await click('[data-document="field-story"]');
      await wait(()=>q('.area-reading-text')?.textContent.includes('Again'),'repeat');
      const start=selectLast('blue heron');await named('批注选段');
      fill(q('.area-detail details textarea'),'保留草稿');
      choose(q('.area-detail details select'),'coral');
      await nav('library');await nav('reading');
      await wait(()=>q('.area-detail details textarea')?.value==='保留草稿','draft');
      if(q('.area-detail details select').value!=='coral'||q('.area-detail blockquote').textContent!=='blue heron')throw Error('draft fields');
      await named('保存选段标注');await wait(()=>q('mark[data-color=coral]'),'saved');
      if(q('.area-reading-text mark').previousSibling.textContent.length!==start)throw Error('wrong occurrence');
      """#)
    let reopenedReader = RSSReaderStore(
      fileURL: root.appendingPathComponent("reader.json"), userDefaults: defaults)
    let savedMark = try XCTUnwrap(reopenedReader.highlights(for: "field-story").first)
    XCTAssertEqual(savedMark.text, "blue heron")
    XCTAssertEqual(savedMark.note, "保留草稿")
    try await step(
      "11 · touch and viewport",
      #"""
      const btn=by('button','收藏'),height=btn.getBoundingClientRect().height;
      if(innerWidth!==744||height<44||document.documentElement.scrollWidth>innerWidth)throw Error('layout '+innerWidth+' / '+height+' / '+document.documentElement.scrollWidth);
      const language=q('#workbench-language'),exit=q('#close-session');
      if(language.getBoundingClientRect().height<44||exit.getBoundingClientRect().width<44)throw Error('toolbar touch targets');
      btn.focus();if(document.activeElement!==btn)throw Error('keyboard focus');
      """#)
    window.setContentSize(NSSize(width: 390, height: 840))
    try await step(
      "02 · narrow search, metadata selection and repeated passages",
      #"""
      await nav('writing');
      const input=q('#search'), body=q('#body');
      const selected=el=>el.value.slice(el.selectionStart,el.selectionEnd);
      const key=(el,key)=>el.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true}));
      const search=async term=>{
        await click('#back-to-list'); fill(input,term);
        if(q('#empty-list').textContent!=='正在搜索…')throw Error('pending state');
        await wait(()=>q('#drafts mark')?.textContent===term,term);
      };
      // Fail one request to verify retry keeps the query and reaches the real server.
      await click('#back-to-list');
      const fetchNormally=window.fetch;
      window.fetch=(url,options)=>url==='/api/search' ? Promise.reject(new TypeError('offline')) : fetchNormally(url,options);
      try {
        fill(input,'SummaryNeedle');
        await wait(()=>!q('#search-retry').hidden,'search error');
      } finally { window.fetch=fetchNormally; }
      await click('#search-retry');await wait(()=>q('#drafts mark')?.textContent==='SummaryNeedle','retry');
      if(input.value!=='SummaryNeedle'||!q('#search-retry').hidden)throw Error('retry state');
      for(const [word,field] of [['TagNeedle','#edit-tags'],['SummaryNeedle','#edit-summary']]){
        await search(word);
        const mark=q('#drafts mark').getBoundingClientRect(),row=q('#drafts .draft-summary').getBoundingClientRect();
        if(mark.width===0||mark.bottom>row.bottom+1||mark.right>innerWidth)throw Error('hidden match');
        key(input,'ArrowDown');
        if(document.activeElement!==q('#drafts button'))throw Error('first result focus');
        key(document.activeElement,'ArrowUp');
        if(document.activeElement!==input)throw Error('return to search');
        key(input,'Enter');
        await wait(()=>document.activeElement===q(field)&&selected(q(field))===word,'metadata selection');
        if(!q(field).checkVisibility()||innerWidth!==390)throw Error('metadata layout');
        if(field==='#edit-tags'){
          fill(q(field),'岸边 · 码头\n🌊 '+word);
          await search(word);await click('#drafts button');
          await wait(()=>document.activeElement===q(field)&&selected(q(field))===word,'multiline tag range');
        }
      }
      await search('River notes');await click('#drafts button');
      await wait(()=>document.activeElement===body&&selected(body)==='River notes','body selection');
      fill(body,'🌊 [Bay] then [bay] and [BAY].');
      await search('[Bay]');await click('#drafts button');
      await wait(()=>!q('#body-matches').hidden,'repeat controls');
      if(q('#match-position').textContent!=='正文 · 1 / 3')throw Error('match count');
      await click('#match-previous');if(selected(body)!=='[BAY]')throw Error('previous wrap');
      await click('#match-next');await click('#match-next');
      if(selected(body)!=='[bay]'||document.documentElement.scrollWidth>innerWidth)throw Error('next match layout');
      await click('#match-close');
      if(!q('#body-matches').hidden||document.activeElement!==body)throw Error('close match navigation');
      await click('#back-to-list');fill(input,'unmatched term 89421');
      await wait(()=>q('#empty-list').textContent==='没有匹配的文章。','empty result');
      fill(input,'');await click('#drafts button[data-id="'+first+'"]');
      await wait(()=>body.value.startsWith('🌊'),'recovered unsaved text');
      """#)
    try await step(
      "02 · keep the search list open across a delayed article read",
      #"""
      await wait(()=>!q('#refresh').disabled,'previous open completed');
      await click('#back-to-list');fill(q('#search'),'[Bay]');
      await wait(()=>q('#drafts mark')?.textContent==='[Bay]','first query');
      const normalFetch=window.fetch;
      let resume;
      window.fetch=async(url,options)=>{
        if(url==='/api/open')await new Promise(resolve=>resume=resolve);
        return normalFetch(url,options);
      };
      try {
        await click('#drafts button');await wait(()=>!!resume,'delayed read');
        q('#search').focus();fill(q('#search'),'SummaryNeedle');
      } finally { window.fetch=normalFetch; resume?.(); }
      await wait(()=>!q('#refresh').disabled&&q('#drafts mark')?.textContent==='SummaryNeedle','new search');
      if(document.activeElement!==q('#search')||!q('#drafts mark').getBoundingClientRect().width)
        throw Error('late article response hid search');
      """#)
    try await step(
      "02 · return to the edited article",
      #"""
      fill(q('#search'),'');await click('#drafts button[data-id="'+first+'"]');
      await wait(()=>!q('#refresh').disabled&&q('#body').getBoundingClientRect().width,'editor visible');
      """#)
    window.setContentSize(NSSize(width: 744, height: 940))
    try await step(
      "03 · decoded article image, caption and internal link",
      #"""
      fill(q('#body'),'River notes\n\n![river](/field.png "River caption")\n\n[Other article]('+route+')');
      await click('#preview');await wait(()=>q('#preview-content img')?.naturalWidth>0,'decoded image');
      if(!q('#preview-content').textContent.includes('River caption'))throw Error('caption');
      await click('.preview-link');await wait(()=>q('#preview-content aside')?.textContent.includes('Sea'),'linked article');
      await click('#close-preview');await click('#save');await wait(()=>q('#notice').textContent==='已保存到 Mac。','saved');
      """#)
    try await step(
      "05 · snapshot restoration and recovery",
      #"""
      await click('#create-version');await wait(()=>q('#notice').textContent.includes('已保存版本'),'snapshot');
      await click('#load-versions');await wait(()=>q('#version-list').options.length,'history'); const version=q('#version-list').value;
      fill(q('#body'),'Recovery needle');await click('#save');await wait(()=>q('#notice').textContent==='已保存到 Mac。','edited');
      await click('#load-versions');await wait(()=>[...q('#version-list').options].some(o=>o.value===version),'reload');
      choose(q('#version-list'),version);await click('#restore-version');await wait(()=>q('#body').value.includes('River caption'),'restored');
      await click('#load-versions');await wait(()=>q('#version-list').options.length>=2,'safety snapshot');
      choose(q('#version-list'),q('#version-list').options[0].value);await click('#restore-version');await wait(()=>q('#body').value==='Recovery needle','undo restore');
      """#)
    try await step(
      "06 · template, category and URL slug",
      #"""
      await click('#new');fill(q('#new-title'),'Template article');q('#new-template').selectedIndex=1;q('#new-form').requestSubmit();
      await wait(()=>q('#article-title').textContent==='Template article'&&q('#body').value.length>8,'expanded template');
      const editor=q('#body');fill(editor,'# Part one\n\nFirst passage\n\n# Part two\n\n/h2');
      editor.setSelectionRange(editor.value.length,editor.value.length);
      editor.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true}));
      if(!editor.value.endsWith('## '))throw Error('slash command');
      await click('#show-outline');await wait(()=>q('#outline-list details'),'foldable sections');
      const section=q('#outline-list details');section.open=true;await wait(()=>section.querySelector('textarea'),'section editor');
      const text=section.querySelector('textarea');text.value=text.value.replace('First passage','Edited passage');
      await named('应用章节修改');if(!editor.value.includes('Edited passage')||!editor.value.includes('# Part two'))throw Error('section edit');
      fill(q('#edit-categories'),'Field\nTravel');fill(q('#edit-slug'),'template-field');
      await click('#save');await wait(()=>q('#notice').textContent==='已保存到 Mac。','metadata');
      """#)
    try await step(
      "07 · library citation, backlink and annotation changes",
      #"""
      await nav('library');await click('[data-document]');await wait(()=>q('.area-reading-text')?.textContent.includes('Birds'),'library');
      await named('继续读取正文');await wait(()=>q('.area-reading-text').textContent.includes('Observation 1200:'),'second reading page');
      const scroller=document.scrollingElement.scrollHeight>innerHeight+900?document.scrollingElement:q('#area-panel');
      scroller.scrollTop=880;const position=scroller.scrollTop;
      if(position<500)throw Error('long source did not scroll');
      await nav('writing');await nav('library');
      await wait(()=>q('.area-reading-text')?.textContent.includes('Observation 1200:')&&Math.abs(scroller.scrollTop-position)<4,'loaded extent and scroll');
      selectLast('river');await named('批注选段');fill(q('.area-detail details textarea'),'Original note');await named('保存选段标注');
      await wait(()=>q('.area-detail mark'),'mark');await named('编辑标注','summary');
      fill(by('summary','编辑标注').parentElement.querySelector('textarea'),'Edited note');await named('保存修改');
      await wait(()=>q('.area-detail').textContent.includes('Edited note'),'edited note');
      await named('编辑标注','summary');await named('删除标注');await wait(()=>!q('.area-detail mark'),'removed note');
      selectLast('river');await named('引用到文章','summary');
      const pick=by('summary','引用到文章').parentElement.querySelector('select');await wait(()=>pick.options.length>1,'targets');choose(pick,first);
      await named('插入并保存摘录');await wait(()=>by('h3','引用这份资料的文章'),'backlink');
      """#)
    try await step(
      "08 · RSS original, extraction and citation",
      #"""
      await nav('reading');await wait(()=>by('a','打开原文'),'original');if(!by('a','打开原文').href.endsWith('/original'))throw Error('original URL');
      await named('提取全文');await wait(()=>q('.area-reading-text')?.textContent.includes('Field observation 12'),'extracted');
      if(!q('.area-actions').parentElement||!q('.area-detail').textContent.includes('缓存全文'))throw Error('source kind');
      selectLast('Field observation 12');await named('引用到文章','summary');
      const pick=by('summary','引用到文章').parentElement.querySelector('select');await wait(()=>pick.options.length,'targets');choose(pick,second);
      await named('插入并保存摘录');await wait(()=>q('#notice').textContent.includes('摘录已保存'),'RSS citation');
      """#)
    try await step(
      "09 · batch attachments, reference counts, target and gallery",
      #"""
      await nav('images');await wait(()=>all('.media-grid input').length===2,'media');
      all('.media-grid input').forEach(c=>c.click());await click('[data-path="static/field.png"]');
      let pick=q('select[aria-label="目标文章"]');await wait(()=>pick.options.length>2 && idle(),'target');choose(pick,second);
      await named('勾选图片加入文章');await wait(()=>q('#notice').textContent.includes('附件中')&&pick.value===second,'batch');
      await wait(()=>!by('button','整理文章图集').disabled,'gallery');await named('整理文章图集');await wait(()=>all('[data-gallery] fieldset').length===2,'figures');
      fill(q('[data-gallery] input'),'New caption');await named('下移');await named('保存图集');
      // The save notice precedes the asynchronous refresh of the target articles.
      await wait(()=>q('#notice').textContent.includes('图集已保存') && idle(),'gallery saved');
      choose(pick,first);
      await wait(()=>pick.value===first && idle(),'first article selected');
      await named('加入文章');
      await wait(()=>by('.area-detail button','河岸手记') && by('.area-detail button','海边手记'),'both referencing articles');
      await nav('library');await nav('images');await wait(()=>q('select[aria-label="目标文章"]')?.value===first,'remember target');
      """#)
    try await step(
      "10 · structured merge and staging",
      #"""
      await nav('site');await named('Git 冲突');await named('content/field.md');
      await wait(()=>all('.conflict-versions fieldset select').length===2,'field and body conflicts');
      const picks=all('.conflict-versions fieldset select');choose(picks[0],'remote');choose(picks[1],'local');
      await named('生成合并结果');await wait(()=>q('.area-detail textarea').value.includes('title: Incoming branch text'),'composed');
      if(!q('.area-detail textarea').value.endsWith('Local branch text\n'))throw Error('body choice');
      await named('暂存解决结果');await wait(()=>q('.area-detail').textContent.includes('没有可在浏览器解决'),'stage');
      await named('运行项目检查');
      const changedFile=()=>all('.area-facts button').find(b=>b.textContent.endsWith('content/river.md'));
      await wait(()=>changedFile()&&idle(),'changed article');changedFile().click();
      await wait(()=>document.body.dataset.area==='writing'&&q('#article-title').textContent==='河岸手记','open scanned article');
      """#)
    try await step(
      "12 · English interface selection",
      #"""
      if(document.documentElement.lang!=='zh-Hans')throw Error('Chinese');
      choose(q('#workbench-language'),'en');
      """#)
    func waitForInterface(_ condition: String, line: UInt = #line) async throws {
      do {
        try await page.waitForWorkbench(condition)
      } catch {
        let diagnostic = try? await page.evaluateJavaScript(
          """
          JSON.stringify({
            width:innerWidth, total:document.documentElement.scrollWidth, lang:document.documentElement.lang,
            area:document.body.dataset.area, site:document.querySelector('#site-name')?.clientWidth,
            required:document.querySelector('#site-name')?.scrollWidth,
            selected:document.querySelector('[data-document=field-story]')?.getAttribute('aria-current')
          })
          """)
        XCTFail(condition + " · " + (diagnostic as? String ?? ""), line: line)
        throw error
      }
    }
    try await waitForInterface(
      "document.documentElement.lang==='en' && !!document.querySelector('#drafts button')")
    try await waitForInterface(
      "document.querySelector('#global-search').getAttribute('aria-label')==='Search'"
    )
    try await waitForInterface(
      "document.querySelector('#writing-filter-pills').getAttribute('aria-label')==='Article Filters'"
    )
    for width in [390, 507, 651, 744, 900, 960, 1024, 1280] {
      window.setContentSize(NSSize(width: width, height: 900))
      try await waitForInterface(
        """
        innerWidth===\(width) && document.documentElement.scrollWidth<=innerWidth &&
        document.querySelector('#compact-device').contains(document.querySelector('#device-profile'))===(innerWidth<900)
        """)
    }
    window.setContentSize(NSSize(width: 390, height: 805))
    try await waitForInterface(
      "innerWidth===390 && document.querySelector('#site-name').clientWidth >= document.querySelector('#site-name').scrollWidth"
    )
    _ = try await page.evaluateJavaScript("document.querySelector('#reading-nav').click()")
    let restoredReading =
      "document.body.dataset.area==='reading' && !!document.querySelector('.area-content.showing-detail .area-reading-text') && document.querySelector('[data-document=field-story]')?.getAttribute('aria-current')==='page'"
    try await waitForInterface(restoredReading)
    _ = try await page.evaluateJavaScript("window.readingPageBeforeReload = true")
    page.reload()
    try await waitForInterface("!window.readingPageBeforeReload && " + restoredReading)
    XCTAssertTrue(f.store.draft(for: f.first.id)?.bodyMarkdown.contains("> river") == true)
    XCTAssertTrue(
      f.store.draft(for: f.second.id)?.bodyMarkdown.contains("> Field observation 12") == true)
    let gallery = try XCTUnwrap(f.store.draft(for: f.second.id)?.bodyMarkdown)
    XCTAssertTrue(gallery.contains("![shore](/shore.png \"New caption\")"))
    XCTAssertEqual(
      f.store.drafts.first(where: { $0.slug == "template-field" })?.categories, ["Field", "Travel"])
  }
}
