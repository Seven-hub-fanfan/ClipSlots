#if DEBUG || CINEMAP_INSPECTION
import AppKit
import WebKit
import ClipSlotsKit

@MainActor enum CinemapDeletionRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_CINEMAP_DELETE_REGRESSION"] == "1",
              let path = env["CLIPSLOTS_DATA_DIR"], path.hasPrefix("/private/tmp/clipslots-cinemap-"),
              let report = env["CLIPSLOTS_CINEMAP_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run(root: URL(fileURLWithPath: path), report: URL(fileURLWithPath: report))) }
            catch { print("Deletion regression failed: \(error)"); exit(1) }
        }
        Timer.scheduledTimer(withTimeInterval: 150, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(root: URL, report: URL) async throws -> Int32 {
        let owner = CinemapWorkspaceOwner()
        let web = owner.mount(root: root, dark: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Cinemap deletion regression"
        window.collectionBehavior = [.moveToActiveSpace]
        window.center()
        window.contentView = web; window.makeKeyAndOrderFront(nil); window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true); owner.setActive(true)
        func read(_ source: String, target: WKWebView? = nil) async throws -> Any? {
            try await withCheckedThrowingContinuation { continuation in
                (target ?? web).callAsyncJavaScript(source, arguments: [:], in: nil, in: .page) {
                    continuation.resume(with: $0.map { Optional($0) })
                }
            }
        }
        func wait(_ source: String, target: WKWebView? = nil) async -> Bool {
            for iteration in 0..<500 {
                if target == nil && iteration % 20 == 0 && !window.occlusionState.contains(.visible) {
                    window.orderFrontRegardless()
                    NSApp.activate(ignoringOtherApps: true)
                }
                if (try? await read(source, target: target)) as? Bool == true { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        func waitNative(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            checks.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL") \(name)")
        }
        let inner = "const iw=document.querySelector('#studio')?.contentDocument?.querySelector('#ws')?.contentWindow; const w=iw?.__workshop;"
        check(await wait("return !!window.__cloudApp && document.documentElement.dataset.homeReady!==undefined;"),
              "Original home and host adapter load")
        _ = try await read("""
        const r=await fetch('/api/scenes',{method:'POST',headers:{'Content-Type':'application/json'},
          body:JSON.stringify({action:'create',name:'删除验证',starter:'blank'})}).then(r=>r.json());
        window.testProject=r.data.id;
        await window.__cloudApp.openProject(r.data.id);
        return true;
        """)
        check(await wait(inner + "return !!w && !!iw.__imm?.region && window.__cloudApp.entryDiagnostics()?.status==='interactive';"),
              "Original blank world and original region controller become interactive")
        let settled = await wait(inner + """
        return window.__cloudApp.entryDiagnostics()?.stages?.entryEnded>0
          && w?.renderer?.info?.render?.frame>0 && !w.bgBusy?.()
          && iw?.document.visibilityState==='visible';
        """)
        check(settled, "Original entry animation and editor background operations settle before input")
        if !settled {
            let evidence = try? await read(inner + """
            const studio=document.querySelector('#studio'),frame=studio?.contentDocument?.querySelector('#ws');
            return {entry:window.__cloudApp.entryDiagnostics(),bgBusy:w?.bgBusy?.(),
              rendererFrame:w?.renderer?.info?.render?.frame,visibility:document.visibilityState,
              studioVisibility:studio?.contentDocument?.visibilityState,innerVisibility:iw?.document.visibilityState,
              workspaceHidden:document.getElementById('workspace')?.hidden,
              studio:{hidden:studio?.hidden,style:studio?.getAttribute('style')},
              frame:{hidden:frame?.hidden,style:frame?.getAttribute('style')}};
            """)
            print("SETTLE DIAGNOSTIC: \(evidence ?? "unavailable")")
            print("WINDOW DIAGNOSTIC: visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue) foreground=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) fixture=\(ProcessInfo.processInfo.processIdentifier)")
            let result: [String: Any] = ["checks": checks, "completed": false, "failed": 1,
                                         "settleEvidence": evidence ?? NSNull()]
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]).write(to: report)
        }
        guard settled else { throw NSError(domain: "CinemapFixture", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Original editor is still hidden or busy; stop before sending input."]) }
        _ = try await read(inner + """
        if(!w||!iw.__imm?.region)throw new Error('Original editor not ready');
        const kind=w.KINDS.get('tree');await w.ensureKinds([kind]);
        window.testBefore=w.objects.length;
        const objects=[[-4,0,0],[0,0,0],[4,0,0]].map(p=>w.add(kind,{},p));
        objects.forEach(o=>w.autoBase(o)); w.groundFlush();w.saver.touch();
        w.setTool('select',true);w.select(null);
        w.controls.target.set(0,0,0);w.camera.position.set(0,35,35);w.controls.update();
        iw.__imm.region.setRect(objects[0].g.position.clone().addScalar(-8),
          objects[2].g.position.clone().addScalar(8));
        window.testSelected=iw.__imm.region.selection().length;
        window.testUndoDepth=w.undo.depth;
        w.renderer.domElement.tabIndex=0;w.renderer.domElement.focus();iw.focus();
        return window.testSelected;
        """)
        check((try? await read("return window.testSelected>=3;")) as? Bool == true,
              "Original rectangular selection includes the three fixture objects")
        func key(_ code: UInt16, text: String) async {
            window.makeKeyAndOrderFront(nil); window.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        func diagnostic(_ label: String) async {
            let result = try? await read(inner + """
            return JSON.stringify({objects:w?.objects?.length,before:window.testBefore,undo:w?.undo?.depth,
              undoBefore:window.testUndoDepth,region:iw?.__imm?.region?._state?.(),tool:w?.tool,
              host:!!iw?.ClipSlotsCinemapHost,bgBusy:w?.bgBusy?.(),visibility:iw?.document?.visibilityState,
              drag:!!w?.drag,stroke:!!w?.stroke,ghost:!!w?.ghost,paintBusy:!!w?.paintBusy,
              indoor:!!iw?.__interior?.inside,shoot:!!iw?.__shoot?.on,roam:!!iw?.__roam?.on,
              classes:iw?.document?.body?.className,
              focus:iw?.document?.activeElement?.tagName,input:iw?.document?.getElementById('delete-text-fixture')?.value,
              current:window.__cloudApp.current()?.id,home:!document.getElementById('home')?.hidden,
              assets:!document.getElementById('assetsPage')?.hidden,
              assetPages:document.querySelectorAll('#assetsPage').length,
              entry:window.__cloudApp.entryDiagnostics()?.status});
            """)
            print("DIAGNOSTIC \(label): \(result ?? "unavailable")")
            print("NATIVE NAVIGATION: \(owner.regressionHostEvidence)")
        }
        await diagnostic("before region Backspace")
        await key(51, text: "\u{7f}")
        await diagnostic("region Backspace")
        check((try? await read(inner + "return !document.getElementById('workspace').hidden && window.__cloudApp.current()?.id===window.testProject;")) as? Bool == true,
              "Native Backspace after region selection stays in the same editor")
        check((try? await read(inner + "return w.objects.length===window.testBefore && w.undo.depth===window.testUndoDepth+1;")) as? Bool == true,
              "Region Delete erases the whole group with one undo record")
        _ = try await read(inner + "await w.undo.undo();return true;")
        check(await wait(inner + "return w.objects.length===window.testBefore+3;"),
              "One original Undo restores all three objects")
        _ = try await read(inner + "iw.__imm.region.clear();w.select(w.objects.find(o=>o.kind.id==='tree'));w.renderer.domElement.focus();iw.focus();return true;")
        await key(117, text: "\u{f728}")
        await diagnostic("single Delete")
        check((try? await read(inner + "return !document.getElementById('workspace').hidden && w.objects.length===window.testBefore+2;")) as? Bool == true,
              "Native forward Delete preserves the original single-object delete")
        _ = try await read(inner + "await w.undo.undo();return true;")
        check(await wait(inner + "return w.objects.length===window.testBefore+3 && !w.bgBusy?.();"),
              "Single-object Undo restores the model before editing text")
        _ = try await read(inner + "const input=iw.document.createElement('input');input.id='delete-text-fixture';input.value='ABC';iw.document.body.append(input);input.focus();input.setSelectionRange(3,3);return true;")
        await key(51, text: "\u{7f}")
        await diagnostic("text Backspace")
        check((try? await read(inner + "return iw.document.getElementById('delete-text-fixture').value==='AB' && w.objects.length===window.testBefore+3;")) as? Bool == true,
              "Backspace edits focused text without deleting models")
        _ = try await read(inner + "iw.document.getElementById('delete-text-fixture').remove();return true;")
        _ = try await read("window.ClipSlotsCinemapHost.receive('projectAction',{kind:'reset',id:window.testProject});return true;")
        check(await wait(inner + """
        if(window.ClipSlotsCinemapHost.navigating)return false;
        const r=await fetch('/api/scenes?id='+window.testProject).then(r=>r.json());
        const rows=await fetch('/api/scenes').then(r=>r.json());
        window.testBackup=rows.data.find(r=>r.name.includes('恢复前副本'));
        return !!window.testBackup && window.__cloudApp.current()?.id===window.testProject
          && window.__cloudApp.entryDiagnostics()?.status==='interactive'
          && !!w && w.objects.length===window.testBefore;
        """), "Active reset saves a copy and reopens the original starter in the same project")
        await diagnostic("active reset")
        check((try? await read("""
        const r=await fetch('/api/scenes?id='+window.testBackup?.id).then(r=>r.json());
        return r.data?.data?.objects?.length===window.testBefore+3;
        """)) as? Bool == true, "Reset backup retains all three previously edited objects")
        check(await wait(inner + """
        return window.__cloudApp.entryDiagnostics()?.stages?.entryEnded>0
          && !!w && !w.bgBusy?.() && w.objects.length===window.testBefore;
        """), "Reset starter finishes its original background build before the next project operation")
        _ = try await read("window.ClipSlotsCinemapHost.receive('projectAction',{kind:'delete',id:window.testProject});return true;")
        let deleted = await wait("""
        if(window.ClipSlotsCinemapHost.navigating)return false;
        const response=await fetch('/api/scenes?id='+window.testProject);
        const trash=await fetch('/api/scenes?trash=1').then(r=>r.json());
        return response.status===404 && trash.data.some(row=>row.id===window.testProject);
        """)
        check(deleted, "Host project deletion commits to Cinemap Trash")
        await diagnostic("project deletion")
        _ = try await read("window.ClipSlotsCinemapHost.receive('projectAction',{kind:'restore',id:window.testProject});return true;")
        let restored = await wait("""
        if(window.ClipSlotsCinemapHost.navigating)return false;
        const response=await fetch('/api/scenes?id='+window.testProject);
        const trash=await fetch('/api/scenes?trash=1').then(r=>r.json());
        return response.ok && !trash.data.some(row=>row.id===window.testProject);
        """)
        check(deleted && restored, "Host Trash restore returns the previously deleted project")
        let sidebar = owner.mountSidebar(root: root, dark: false)
        let sideWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 264, height: 650),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        sideWindow.contentView = sidebar;sideWindow.makeKeyAndOrderFront(nil)
        _ = try await read("window.ClipSlotsCinemapHost.receive('navigate',{kind:'assets'});return true;")
        check(await wait("return !document.getElementById('assetsPage')?.hidden && !window.ClipSlotsCinemapHost.navigating;"),
              "Original Cinemap asset page opens without adopting a project")
        check(await waitNative { owner.sidebarCollapsed }, "Opening Cinemap assets collapses the shared sidebar")
        await diagnostic("assets open")
        check(await wait("return document.querySelector('aside')?.dataset.collapsed==='true';", target: sidebar),
              "Asset collapse reaches the actual sidebar")
        _ = try await read("document.getElementById('collapse').click();return true;", target: sidebar)
        check(await wait("return document.querySelector('aside')?.dataset.collapsed==='false';", target: sidebar),
              "Sidebar can be manually expanded while browsing assets")
        _ = try await read("document.querySelector('[data-kind=assets]').click();return true;", target: sidebar)
        check(await wait("return document.querySelector('aside')?.dataset.collapsed==='true';", target: sidebar),
              "Clicking assets again applies its default collapse behavior")
        check(await wait("return !window.ClipSlotsCinemapHost.navigating && location.hash==='#assets' && !document.getElementById('assetsPage')?.hidden;"),
              "Repeated asset navigation settles without reopening the library after close")
        _ = try await read("location.hash='';return true;")
        check(await wait("return document.getElementById('assetsPage')?.hidden===true;"),
              "Original asset close route returns to homepage")
        check(await waitNative { !owner.sidebarCollapsed }, "Closing Cinemap assets re-expands the shared sidebar")
        await diagnostic("assets close")
        let sidebarActions = await wait("return !!window.ClipSlotsCinemapSidebar && document.querySelector('.ia-row-menu')!==null;", target: sidebar)
        check(sidebarActions,
              "Cinemap sidebar exposes project actions")
        check((try? await read("""
        return !document.getElementById('appearance')&&!document.querySelector('.sidebar-brand')
          && !document.title.includes('ClipFlow') && !document.querySelector('#collapse');
        """, target: sidebar)) as? Bool == true, "Embedded sidebar leaves the collapse control to shared native chrome")
        for dark in (sidebarActions ? [false, true] : []) {
            owner.setTheme(dark)
            _ = try await read("document.querySelector('.ia-row-menu').click();return true;", target: sidebar)
            check((try? await read("""
            const menu=document.querySelector('.sidebar-context'),r=menu?.getBoundingClientRect();
            return !!r&&r.x>=0&&r.y>=0&&r.right<=innerWidth&&r.bottom<=innerHeight
              &&menu.contains(document.elementFromPoint(r.x+15,r.y+15));
            """, target: sidebar)) as? Bool == true, "\(dark ? "Dark" : "Light") project menu paints above rows and stays inside viewport")
            let image: NSImage? = await withCheckedContinuation { continuation in
                sidebar.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) }
            }
            if let tiff=image?.tiffRepresentation, let bitmap=NSBitmapImageRep(data:tiff),
               let png=bitmap.representation(using:.png,properties:[:]) {
                try png.write(to: report.deletingLastPathComponent().appendingPathComponent(dark ? "menu-dark.png" : "menu-light.png"))
            }
            _ = try await read("document.getElementById('projects').dispatchEvent(new Event('scroll'));return true;", target: sidebar)
            check((try? await read("return !document.querySelector('.sidebar-context');", target: sidebar)) as? Bool == true,
                  "Scrolling dismisses the \(dark ? "dark" : "light") stale menu")
        }
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let result: [String: Any] = ["checks": checks, "failed": failed, "completed": true,
                                    "host": owner.regressionHostEvidence]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted,.sortedKeys]).write(to: report)
        window.orderOut(nil);sideWindow.orderOut(nil)
        return failed == 0 ? 0 : 1
    }
}
#endif
