#if DEBUG
import AppKit
import ClipSlotsKit
import WebKit

extension CanvasWorkspaceView {
    @MainActor func runProjectTrashProbe(directory: URL) async {
        var passed = 0, failures: [String] = []
        var complete = false
        defer {
            let report: [String: Any] = ["passed": passed, "failures": failures, "complete": complete,
                "expectedCrateSubmissions": 0, "scope": "isolated WebKit sidebar, live Canvas storage and Cinemap loopback API"]
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"))
            NSApp.terminate(nil)
        }
        func check(_ flag: Bool, _ label: String) {
            if flag { passed += 1 } else { failures.append(label) }
            NSLog("[ProjectTrash] \(flag ? "PASS" : "FAIL") \(label)")
        }
        func pause() async { try? await Task.sleep(for: .milliseconds(100)) }
        canvas.isLibraryExpanded = false
        guard let owner = WorkspaceProjectSidebarProbeBridge.current else { check(false, "sidebar mounted"); return }
        owner.sidebarCollapsed = false
        for _ in 0..<100 where !owner.regressionSidebarReady { await pause() }
        guard let web = owner.regressionSidebarWebView, owner.regressionSidebarReady else {
            check(false, "sidebar ready"); return
        }
        func js(_ code: String) async -> Any? { try? await web.evaluateJavaScript(code) }
        func wait(_ expression: String, steps: Int = 70) async -> Bool {
            for _ in 0..<steps {
                if (await js(expression)) as? Bool == true { return true }
                await pause()
            }
            return false
        }
        func click(_ selector: String) async { _ = await js("document.querySelector('\(selector)').click()") }
        func capture(_ name: String) async {
            if let image = try? await web.takeSnapshot(configuration: nil),
               let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
               let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
        check(await wait("""
            (()=>{const entry=document.querySelector('#trash-projects'),workflows=document.querySelector('[data-kind="templates"]');
            return entry.previousElementSibling===workflows&&entry.getBoundingClientRect().height===workflows.getBoundingClientRect().height
              &&entry.getBoundingClientRect().height>0;})()
            """), "Canvas trash entry follows Workflows and uses the same row height")
        let original = canvas.activeProjectId
        for name in ["场景 A", "场景 B", "仅恢复"] {
            let project = canvas.createProject(name: name)
            guard case .deleted = canvas.deleteProject(id: project.id) else {
                check(false, "soft deletion wrote the project archive"); return
            }
        }
        await click("#trash-projects")
        check(await wait("document.querySelectorAll('[data-trash-id]').length===3&&!document.querySelector('#select-trash').disabled"),
              "Canvas lists only its three deleted projects")
        await click("#search-trigger")
        _ = await js("const field=document.querySelector('#search');field.value='仅恢复';field.dispatchEvent(new Event('input'));")
        await click("#select-trash")
        check(await wait("document.querySelectorAll('[data-trash-id]').length===1&&document.querySelector('#projects input').checked"),
              "select all applies only to the matching search result")
        await click("#search-trigger")
        check(await wait("document.querySelector('#select-trash').indeterminate"), "selecting one yields the mixed state")
        await click("#restore-trash")
        check(await wait("document.querySelectorAll('[data-trash-id]').length===2")
            && canvas.projects.contains(where: { $0.name == "仅恢复" }) && canvas.activeProjectId == original,
            "restore returns a Canvas project without changing the active project")
        await click("#select-trash")
        check(await wait("document.querySelectorAll('[data-trash-id]:checked').length===2"), "Canvas select all checks both rows")
        check(await wait("""
            (()=>{const box=document.querySelector('#projects input').getBoundingClientRect();
            return document.querySelector('#projects .ia-external-project-name').getBoundingClientRect().left-box.right>=8;})()
            """), "project labels keep space beside the checkboxes")
        await capture("canvas-selected")
        await click("#purge-trash")
        check(await wait("document.querySelector('#purging').open&&document.activeElement.value==='cancel'"),
              "purge asks for confirmation and focuses Cancel")
        _ = await js("document.querySelector('#purging').close('cancel')")
        check((try? canvas.loadProjectTrash().count) == 2, "cancel changes no project archive")
        await click("#purge-trash")
        _ = await js("document.querySelector('#purging').close('purge')")
        check(await wait("!document.querySelector('#empty').hidden&&document.querySelector('#select-trash').disabled")
              && (try? canvas.loadProjectTrash().isEmpty) == true, "Canvas batch purge removes both archives and shows the empty state")
        let seeded = try? await web.callAsyncJavaScript("""
            const post=async body=>{const r=await fetch('/api/scenes',{method:'POST',
              headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});if(!r.ok)throw Error(await r.text());return r.json()};
            const worlds=[];
            for(const name of ['世界 A','世界 B','活动世界']){
              const {data}=await post({action:'create',starter:'blank',name});
              worlds.push(data.id);
              if(name!=='活动世界') await post({action:'delete',id:data.id});
            }
            return worlds;
            """, arguments: [:], contentWorld: .page)
        guard let worlds = seeded as? [String], worlds.count == 3 else { check(false, "Cinemap fixture created"); return }
        NotificationCenter.default.post(name: .setWorkspaceMode, object: nil,
                                        userInfo: ["mode": WorkspaceMode.cinemap.rawValue])
        check(await wait("window.ClipSlotsCinemapSidebar.inspect().mode==='cinemap'"), "sidebar switched to Cinemap")
        await click("#trash-projects")
        check(await wait("document.querySelectorAll('[data-trash-id]').length===2 && !document.querySelector('#select-trash').disabled"),
              "Cinemap lists its own trash and excludes active worlds and Canvas projects")
        await click("#select-trash")
        check(await wait("document.querySelectorAll('[data-trash-id]:checked').length===2"), "Cinemap select all checks both rows")
        await capture("cinemap-selected")
        await click("#restore-trash")
        check(await wait("!document.querySelector('#empty').hidden&&document.querySelector('#select-trash').disabled"),
              "Cinemap batch restore empties the list")
        let active = try? await web.callAsyncJavaScript("""
            const r=await fetch('/api/scenes');
            return (await r.json()).data.map(row=>row.id);
            """, arguments: [:], contentWorld: .page)
        check(Set(active as? [String] ?? []) == Set(worlds), "both worlds are restored and the active world remains")
        _ = try? await web.callAsyncJavaScript("""
            for (const id of ids) {
              const r=await fetch('/api/scenes',{method:'POST',headers:{'Content-Type':'application/json'},
                body:JSON.stringify({action:'delete',id})});
              if(!r.ok)throw Error(await r.text());
            }
            """, arguments: ["ids": Array(worlds.prefix(2))], contentWorld: .page)
        await click("#trash-projects")
        await click("#trash-projects")
        check(await wait("!document.querySelector('#select-trash').disabled"), "reopened Cinemap trash reloads the server")
        await click("#select-trash")
        await click("#purge-trash")
        check(await wait("document.querySelector('#purging').open&&document.activeElement.value==='cancel'"),
              "Cinemap opens the same permanent deletion confirmation")
        _ = await js("document.querySelector('#purging').close('purge')")
        let cinemapEmpty = await wait("""
            window.ClipSlotsCinemapSidebar.inspect().mode==='cinemap'&&document.querySelector('#trash-projects').ariaPressed==='true'
              &&!document.querySelector('#empty').hidden&&document.querySelectorAll('[data-trash-id]').length===0
            """)
        if !cinemapEmpty, let details = await js("""
            JSON.stringify({mode:window.ClipSlotsCinemapSidebar.inspect().mode,
            trash:document.querySelector('#trash-projects').ariaPressed, rows:document.querySelector('#projects').innerText,
            error:document.querySelector('#error').innerText})
            """) as? String { NSLog("[ProjectTrash] Cinemap empty state: %@", details) }
        check(cinemapEmpty, "Cinemap batch purge clears the trash and leaves the empty state open")
        let persisted = try? await web.callAsyncJavaScript("""
            const [main,trash]=await Promise.all([fetch('/api/scenes'),fetch('/api/scenes?trash=1')]);
            return (await main.json()).data.map(row=>row.id).join()===survivor&&(await trash.json()).data.length===0;
            """, arguments: ["survivor": worlds[2]], contentWorld: .page)
        check(persisted as? Bool == true && canvas.projects.contains(where: { $0.name == "仅恢复" }),
              "final Cinemap state keeps the active world and restored Canvas project intact")
        complete = true
    }
}
#endif
