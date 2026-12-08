#if DEBUG || CINEMAP_INSPECTION
import AppKit
import WebKit
import ClipSlotsKit

@MainActor enum CinemapRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_CINEMAP_REGRESSION"] == "1",
              let root = env["CLIPSLOTS_DATA_DIR"],
              root.hasPrefix("/private/tmp/clipslots-cinemap-"),
              let report = env["CLIPSLOTS_CINEMAP_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                let failures = try await run(root: URL(fileURLWithPath: root), report: URL(fileURLWithPath: report))
                exit(failures == 0 ? 0 : 1)
            } catch {
                print("Original client native check failed: \(error)")
                exit(1)
            }
        }
        Timer.scheduledTimer(withTimeInterval: 240, repeats: false) { _ in
            print("Original client native check exceeded its deadline")
            exit(1)
        }
        // WebKit's visible-frame callbacks need the real AppKit event loop.
        // A hand-pumped RunLoop inside App.init leaves requestAnimationFrame idle.
        NSApplication.shared.run()
        exit(1)
    }
    private static func run(root: URL, report: URL) async throws -> Int {
        let environment = ProcessInfo.processInfo.environment
        let tutorialScript = environment["CLIPSLOTS_CINEMAP_TUTORIAL_SCRIPT"]
        if tutorialScript != nil,
           let rawPort = environment["CLIPSLOTS_CINEMAP_FIXTURE_PORT"],
           let port = UInt16(rawPort), port > 0 {
            var profile = ModelProfile()
            profile.name = "Isolated CineMap fixture"
            profile.model = "fixture-flash"
            profile.endpoint = "http://127.0.0.1:\(port)/v1/chat/completions"
            profile.requiresKey = false
            profile.parameters["thinking"] = ["type": "enabled"]
            var document = ModelWorkspaceDocument()
            document.profiles = [profile]
            document.defaults[ModelPurpose.agent.rawValue] = profile.id
            let repository = ModelWorkspaceRepository(root: root.appendingPathComponent("models"))
            _ = try await repository.save(document, expectedRevision: nil)
        }
        let owner = CinemapWorkspaceOwner()
        var requested: WorkspaceMode?
        let nav = owner.mountNavigation(root: root, dark: true, mode: .canvas) { requested = $0 }
        let web = owner.mount(root: root, dark: true)
        let orbitScript = ProcessInfo.processInfo.environment["CLIPSLOTS_ORBIT_REGRESSION_SCRIPT"]
        if orbitScript?.hasPrefix("/private/tmp/clipslots-orbit-151/") == true {
            web.configuration.userContentController.addUserScript(WKUserScript(source: """
            window.orbitVideos=[];window.orbitErrors=[];window.orbitTransforms=[];
            window.addEventListener('error',e=>orbitErrors.push(e.message));
            const create=document.createElement.bind(document);
            document.createElement=function(tag,...args){
              const el=create(tag,...args);
              if(tag.toLowerCase()==='video'){
                orbitVideos.push(el);el.orbitEvents=[];
                for(const kind of ['loadedmetadata','loadeddata','canplay','play','playing','pause','seeked','error'])
                  el.addEventListener(kind,()=>el.orbitEvents.push({kind,time:el.currentTime,at:performance.now()}));
              }return el;
            };
            const transform=CanvasRenderingContext2D.prototype.setTransform;
            CanvasRenderingContext2D.prototype.setTransform=function(...a){
              if(this.canvas.classList.contains('hz-tt')&&a.length===6&&(a[1]!==0||a[2]!==0)&&orbitTransforms.length<100)
                orbitTransforms.push({a,at:performance.now()});
              return Reflect.apply(transform,this,a);
            };
            """, injectionTime:.atDocumentStart, forMainFrameOnly:true))
        }
        let width = Double(ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_WIDTH"] ?? "") ?? 1280
        let height = Double(ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_HEIGHT"] ?? "") ?? 800
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Cinemap Original Client"
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = web
        window.center()
        NSApp.unhide(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let parkedDeadline = owner.regressionHostEvidence["readinessTimeoutScheduled"] as? Bool == false
        owner.setActive(true)
        let visibleDeadline = owner.regressionHostEvidence["readinessTimeoutScheduled"] as? Bool == true
        func read(_ script: String, target: WKWebView? = nil) async throws -> Any? {
            try await withCheckedThrowingContinuation { c in
                (target ?? web).callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) {
                    c.resume(with: $0.map { Optional($0) })
                }
            }
        }
        func wait(_ script: String, attempts: Int = 160, target: WKWebView? = nil) async -> Bool {
            for _ in 0..<attempts {
                let result = try? await read(script, target: target)
                if result as? Bool == true { return true }
                if result as? String == "__clipslots_failed_entry" { return false }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        func snapshot(_ name: String) async {
            let image: NSImage? = await withCheckedContinuation { continuation in
                web.takeSnapshot(with: nil) { image, _ in continuation.resume(returning: image) }
            }
            if let tiff = image?.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: report.deletingLastPathComponent().appendingPathComponent(name))
            }
        }
        var ready = false
        for _ in 0..<300 {
            ready = (try? await read("return document.documentElement.dataset.homeReady !== undefined && !document.getElementById('home')?.hidden;")) as? Bool == true
            if ready { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        var checks: [[String: Any]] = []
        func check(_ value: Bool, _ name: String) {
            checks.append(["passed": value, "name": name])
            print("\(value ? "PASS" : "FAIL") \(name)")
        }
        check(ready, "Original cloud module mounts original Horizon home")
        check(parkedDeadline && visibleDeadline, "Readiness deadline starts on reveal instead of background prewarming")
        for _ in 0..<40 where !owner.homeReady {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        check(owner.homeReady && owner.loadFailure == nil,
              "Native reveal gate waits for original home marker and compositor frames")
        check(owner.regressionHostEvidence["readinessTimeoutScheduled"] as? Bool == false,
              "Original home readiness cancels the reveal deadline")
        check(CinemapDesktopChrome.headerHeight == 38 && CinemapDesktopChrome.navigationHeight == 28
              && CinemapDesktopChrome.navigationTopInset == 5,
              "Shared Canvas and Cinemap chrome uses original desktop header dimensions")
        let evidence = try? await read("""
        return {url:location.href,theme:document.documentElement.dataset.cmTheme,
          ready:document.documentElement.dataset.homeReady,
          prompt:!!document.querySelector('#worldPrompt'),
          modules:[...document.scripts].map(s=>s.src).filter(s=>s.includes('/app/home/')),
          background:getComputedStyle(document.querySelector('.hz-root')||document.body).backgroundImage};
        """)
        check((try? await read("return location.protocol === 'http:' && location.hostname === '127.0.0.1';")) as? Bool == true,
              "Original absolute resource paths resolve on one loopback HTTP origin")
        check((try? await read("return !!window.cinemapEmbed && !!window.cmHomeTheme;")) as? Bool == true,
              "Original supported host and appearance hooks are present")
        check(owner.mount(root: root, dark: true) === web, "View switches preserve original editor web instance")
        check(WorkspaceMode.canvas.usesCanvasNavigation && WorkspaceMode.cinemap.usesCanvasNavigation
              && !WorkspaceMode.edit.usesCanvasNavigation && !WorkspaceMode.agent.usesCanvasNavigation
              && WorkspaceMode.allCases.count == 4 && WorkspaceMode.editorModes.count == 3,
              "Three visible workspaces share one navigation; the legacy route is internal")
        check(owner.mountNavigation(root: root, dark: true, mode: .canvas,
                                   request: { requested = $0 }) === nav,
              "Canvas navigation prewarms and retains one original client")
        let navWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 28),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        navWindow.contentView = nav
        navWindow.orderFront(nil)
        check(await wait("return document.querySelectorAll('.desktop-shell-space-tabs a').length===3;", target: nav),
              "Workspace navigation renders exactly Space, Canvas and Cinemap")
        let navEvidence = try? await read("""
        const root=document.querySelector('.desktop-shell-space-tabs'),svg=root?.querySelector('svg'),t=svg?.querySelector('text');
        return {width:root?.getBoundingClientRect().width,height:svg?.getBoundingClientRect().height,
          font:t&&getComputedStyle(t).fontSize,gap:root&&getComputedStyle(root).gap,
          blur:svg?.querySelector('feGaussianBlur')?.getAttribute('stdDeviation')};
        """, target: nav)
        check((try? await read("""
        const n=document.querySelector('.desktop-shell-space-tabs'),s=n?.querySelector('svg');
        return n?.getBoundingClientRect().width===252&&s?.getBoundingClientRect().height===24
          &&getComputedStyle(n).gap==='6px'&&s.querySelector('feGaussianBlur')?.getAttribute('stdDeviation')==='2.5';
        """, target: nav)) as? Bool == true, "Original navigation sizes and SVG filter constants remain exact")
        _ = try? await read("document.querySelector('a[href=\"/home?space=cinemap\"]')?.click();return true;", target: nav)
        check(await wait("return document.querySelector('a[aria-current=\"page\"]')?.textContent==='Cinemap';", target: nav)
              && requested == .cinemap, "A route request selects the responsive tab and notifies the host")
        owner.updateNavigation(mode: .cinemap, dark: true,
                               revision: owner.currentNavigationRequestRevision) { requested = $0 }
        check(await wait("return document.querySelector('a[aria-current=\"page\"]')?.textContent==='Cinemap';", target: nav),
              "Committing the requested workspace retains the selected tab")
        checks.append(["name": "Original navigation evidence", "passed": true, "evidence": navEvidence ?? NSNull()])
        navWindow.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        await snapshot("original-home-dark.png")
        owner.setTheme(false)
        check(await wait("return document.documentElement.dataset.cmTheme !== 'dark';"),
              "Native appearance uses original theme function")
        await snapshot("original-home-light.png")
        owner.setTheme(true)
        _ = await wait("return document.documentElement.dataset.cmTheme === 'dark';")
        if let orbitScript, orbitScript.hasPrefix("/private/tmp/clipslots-orbit-151/") {
            let script = try String(contentsOfFile: orbitScript, encoding:.utf8)
            var result = (try await read(script)) as? [String:Any] ?? [:]
            if let images = result.removeValue(forKey:"images") as? [String:String] {
                for (name, uri) in images {
                    guard !name.contains("/"), let base64=uri.split(separator:",",maxSplits:1).last,
                          let bytes=Data(base64Encoded:String(base64)) else { continue }
                    try bytes.write(to:report.deletingLastPathComponent().appendingPathComponent(name+".png"))
                }
            }
            let orbitChecks=result["checks"] as? [[String:Any]] ?? []
            let verificationChecks = checks + orbitChecks
            result["checks"] = verificationChecks
            result["failed"]=verificationChecks.filter{$0["passed"] as? Bool != true}.count
            result["completed"]=true
            result["nativeVisible"]=window.occlusionState.contains(.visible)
            try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:report)
            await snapshot("orbit-home.png")
            return result["failed"] as? Int ?? 1
        }
        if ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_TURNTABLE"] == "1" {
            check(await wait("""
            return !!document.querySelector('#hz-cell-clipflow-rotation-fixture');
            """), "The isolated New York project loads in the original carousel")
            _ = try await read("document.querySelector('#hz-cell-clipflow-rotation-fixture')?.click(); return true;")
            check(await wait("""
            return document.visibilityState === 'visible' &&
              !!document.querySelector('.hz-mon.turning[data-clipflow-starter-preview="city_newyork"] .hz-tt');
            """, attempts: 240), "The selected project uses its starter's original working turntable")
            let rotation = try? await read("""
            const c = document.querySelector('.hz-mon.turning .hz-tt');
            if (!c) return null;
            function sample() {
              const frame = c.getContext('2d').getImageData(0,0,c.width,c.height).data;
              let hash=0, opaque=0, transparent=0;
              for(let i=0;i<frame.length;i+=44) {
                hash=Math.imul(hash^frame[i]^frame[i+1]<<8^frame[i+2]<<16^frame[i+3]<<24,16777619);
                opaque+=frame[i+3]>200; transparent+=frame[i+3]===0;
              }
              return {hash,opaque,transparent};
            }
            const a=sample();
            let b=a;
            for(let i=0;i<8&&a.hash===b.hash;i++){
              await new Promise(r=>setTimeout(r,400));
              b=sample();
            }
            return {a,b,label:document.querySelector('[data-testid="clipflow-turntable-pause"]')?.getAttribute('aria-label')};
            """)
            if let result = rotation as? [String: Any],
               let a = result["a"] as? [String: Int], let b = result["b"] as? [String: Int] {
                check(a["hash"] != b["hash"] && (a["opaque"] ?? 0) > 100 && (b["transparent"] ?? 0) > 100,
                      "Original renderer advances real masked model frames over a transparent background")
            } else {
                check(false, "Original renderer supplies testable turntable pixels")
            }
            checks.append(["name": "New York turntable frame evidence", "passed": true, "evidence": rotation ?? NSNull()])
            await snapshot("new-york-turntable-dark.png")
            _ = try await read("document.querySelector('[data-testid=\"clipflow-turntable-pause\"]')?.click(); return true;")
            check(await wait("return /播放旋转|Play rotation/.test(document.querySelector('[data-testid=\"clipflow-turntable-pause\"]')?.getAttribute('aria-label')||'');"),
                  "Turntable is pausable without opening the world")
            owner.setTheme(false)
            check(await wait("return document.documentElement.dataset.cmTheme !== 'dark' && !!document.querySelector('.hz-mon.turning .hz-tt');"),
                  "New York turntable survives the original light theme switch")
            await snapshot("new-york-turntable-light.png")
            _ = try await read("document.querySelector('#hz-cell-clipflow-static-fixture')?.click(); return true;")
            check(await wait("""
            const monitor=document.querySelector('.hz-mon');
            return monitor && !monitor.classList.contains('turning') && !monitor.dataset.clipflowStarterPreview;
            """), "A project without matching media returns to its own still cover")
        }
        if let tutorialScript {
            let script = try String(contentsOfFile: tutorialScript, encoding: .utf8)
            let result = try await read(script) as? [String: Any] ?? [:]
            let tutorialChecks = result["checks"] as? [[String: Any]] ?? []
            checks += tutorialChecks
            for row in tutorialChecks {
                print("\(row["passed"] as? Bool == true ? "PASS" : "FAIL") \(row["name"] ?? "")")
            }
            check(!tutorialChecks.isEmpty, "Tutorial scenario produced an editor report")
            checks.append(["name": "Tutorial editor evidence", "passed": true,
                           "evidence": result["evidence"] ?? NSNull()])
            await snapshot("tutorial-editor.png")
        }
        if ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_SCENE"] == "1" {
            let templateID = ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_TEMPLATE"] ?? "in_room_cafe"
            guard let resources = CinemapResources.directory,
                  let templates = try JSONSerialization.jsonObject(with: Data(contentsOf:
                    resources.appendingPathComponent("www/_responses/api/templates.json"))) as? [[String: Any]],
                  let template = templates.first(where: { $0["id"] as? String == templateID }),
                  let label = template["name_zh"] as? String ?? template["name"] as? String,
                  let selection = String(data: try JSONSerialization.data(withJSONObject: [templateID, label]),
                                         encoding: .utf8) else {
                throw NSError(domain: "CinemapRegression", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Unknown official template"])
            }
            _ = try? await read("""
            const originalPlay=HTMLMediaElement.prototype.play;
            window.__clipslotsMediaPlayback=[];
            HTMLMediaElement.prototype.play=function(...args){
              const row={path:new URL(this.currentSrc||this.src,location.href).pathname,
                muted:this.muted,readyState:this.readyState,outcome:'pending'};
              window.__clipslotsMediaPlayback.push(row);
              window.__clipslotsRegressionPreviewVideo=this;
              if(window.__clipslotsMediaPlayback.length>100)window.__clipslotsMediaPlayback.shift();
              const promise=Reflect.apply(originalPlay,this,args);
              promise?.then(()=>{row.outcome='playing';},error=>{row.outcome=error.name;});
              return promise;
            };
            [window.__clipslotsRegressionTemplate,window.__clipslotsRegressionLabel]=\(selection);
            [...document.querySelectorAll('button')].find(b=>b.textContent.includes('全部模板')&&b.offsetWidth>0)?.click();
            return true;
            """)
            check(await wait("return document.querySelector('[data-testid=\"horizon-all\"]')?.hidden === false;"), "Original template catalog opens")
            _ = try? await read("""
            const input=document.querySelector('[data-testid="horizon-all"] .hz-all-search input');
            if(input){input.value=window.__clipslotsRegressionLabel;input.dispatchEvent(new Event('input',{bubbles:true}));}
            return true;
            """)
            check(await wait("return [...document.querySelectorAll('.hz-all-card')].some(c=>c.dataset.id===window.__clipslotsRegressionTemplate);"),
                  "Original catalog binds official template \(templateID)")
            _ = try? await read("""
            const card=[...document.querySelectorAll('.hz-all-card')].find(c=>c.dataset.id===window.__clipslotsRegressionTemplate);
            window.__clipslotsRegressionDisplayName=card?.querySelector('.nm')?.textContent;
            card?.click();
            return true;
            """)
            check(await wait("return document.querySelector('.hz-pv:not([hidden]) .hz-pv-name')?.textContent === window.__clipslotsRegressionDisplayName;"),
                  "Original template preview offers enter-world action")
            check(await wait("""
            const p=document.querySelector('.hz-pv:not([hidden])');
            const visible=e=>e.getBoundingClientRect().width>0 && getComputedStyle(e).visibility!=='hidden'
              && getComputedStyle(e).display!=='none';
            return !!p && ([...p.querySelectorAll('video')].some(v=>visible(v)&&v.readyState>=2)
              || [...p.querySelectorAll('canvas')].some(c=>visible(c)&&c.width>0&&c.height>0)
              || [...p.querySelectorAll('img')].some(i=>visible(i)&&i.complete&&i.naturalWidth>0));
            """, attempts: 400), "Original official template preview media decodes")
            if template["preview"] != nil || template["turntable"] != nil {
                check(await wait("""
                const p=document.querySelector('.hz-pv:not([hidden])');
                return !!p?.querySelector('.hz-pv-still.off')
                  && (!!p.querySelector('.hz-orbit.on')
                    || [...p.querySelectorAll('.hz-tt')].some(c=>getComputedStyle(c).visibility!=='hidden'));
                """, attempts: 400), "Original preview activates its intended video or turntable canvas")
            }
            check(await wait("""
            return document.getAnimations().filter(a=>{
              const e=a.effect?.target;
              return e instanceof Element && (e.closest('.hz-pv') || e.closest('.hz-fly'))
                && Number.isFinite(a.effect.getTiming().iterations);
            }).every(a=>a.playState==='finished' || a.playState==='idle');
            """, attempts: 400), "Original preview finishes its finite opening animations")
            _ = try? await read("""
            await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
            return true;
            """)
            let previewGeometry = try? await read("""
            const p=document.querySelector('.hz-pv:not([hidden]) .hz-pv-card');
            const s=p&&getComputedStyle(p),go=p?.querySelector('.hz-pv-go');
            const orbit=p?.querySelector('.hz-orbit.on'),pixels=[];
            if(orbit){
              const ctx=orbit.getContext('2d');
              for(const [x,y] of [[0,0],[.1,.1],[.5,.1],[.9,.1],[.5,.5],[.5,.9]]){
                const px=Math.min(orbit.width-1,Math.floor(x*orbit.width));
                const py=Math.min(orbit.height-1,Math.floor(y*orbit.height));
                pixels.push({x:px,y:py,rgba:[...ctx.getImageData(px,py,1,1).data]});
              }
            }
            const video=window.__clipslotsRegressionPreviewVideo,rawPixels=[],compositing=[];
            if(video?.readyState>=2){
              const c=document.createElement('canvas');
              c.width=Math.round(video.videoWidth/2);c.height=Math.round(video.videoHeight/2);
              const ctx=c.getContext('2d',{willReadFrequently:true});
              ctx.drawImage(video,0,0,c.width,c.height);
              for(const [x,y] of [[0,0],[1,0],[0,1],[1,1],[.1,.1],[.5,.1],[.9,.1]]){
                const px=Math.min(c.width-1,Math.floor(x*c.width));
                const py=Math.min(c.height-1,Math.floor(y*c.height));
                rawPixels.push({x:px,y:py,rgba:[...ctx.getImageData(px,py,1,1).data]});
              }
              for(const readFrequently of [false,true]){
                for(const [name,source] of [['video',video],['canvas',c],['native-orbit-video',video]]){
                  const d=document.createElement('canvas');d.width=2;d.height=1;
                  if(name==='native-orbit-video')d.className='hz-orbit';
                  const dc=d.getContext('2d',{willReadFrequently:readFrequently});
                  dc.fillStyle='white';dc.fillRect(1,0,1,1);
                  dc.globalCompositeOperation='source-in';dc.drawImage(source,0,0,2,1);
                  compositing.push({source:name,readFrequently,
                    left:[...dc.getImageData(0,0,1,1).data],right:[...dc.getImageData(1,0,1,1).data]});
                }
              }
            }
            window.__clipslotsRegressionComposite=compositing;
            return {viewport:{width:innerWidth,height:innerHeight,devicePixelRatio},
              card:p?.getBoundingClientRect().toJSON(),opacity:s?.opacity,transform:s?.transform,
              background:s?.backgroundColor,focusVisible:go?.matches(':focus-visible'),
              activeElement:document.activeElement?.className,
              orbitPixelSamples:pixels,
              rawVideoPixels:rawPixels,videoTime:video?.currentTime,
              sourceInCompositing:compositing,
              videoSize:video&&{width:video.videoWidth,height:video.videoHeight},
              playback:window.__clipslotsMediaPlayback,
              stage:[...p?.querySelectorAll('.hz-pv-stage img,.hz-pv-stage canvas')||[]].map(e=>({
                className:e.className,width:e.width,height:e.height,
                visibility:getComputedStyle(e).visibility,opacity:getComputedStyle(e).opacity}))};
            """)
            checks.append(["name": "Original preview geometry", "passed": true,
                           "evidence": previewGeometry ?? NSNull()])
            if (try? await read("return !!document.querySelector('.hz-pv:not([hidden]) .hz-orbit.on');")) as? Bool == true {
                check((try? await read("""
                return window.__clipslotsRegressionComposite
                  ?.filter(r=>r.source==='native-orbit-video')
                  .every(r=>r.left[3]===0&&r.right[3]===255) === true
                  && window.__clipslotsRegressionComposite.some(r=>r.source==='native-orbit-video');
                """)) as? Bool == true, "Native orbit video preserves the original source-in transparent mask")
            }
            await snapshot("original-template-preview.png")
            _ = try? await read("""
            document.querySelector('.hz-pv:not([hidden]) [data-testid="horizon-preview-enter"]')?.click();
            return true;
            """)
            let sceneReady = await wait("""
            const frame=document.querySelector('#studio'),inner=frame?.contentDocument?.querySelector('#ws');
            return !document.getElementById('workspace')?.hidden && !!inner?.contentDocument?.querySelector('canvas');
            """, attempts: 500)
            check(sceneReady, "Original editor loads original 3D canvas")
            var rendered = false
            if sceneReady {
                rendered = await wait("""
                if(window.__cloudApp?.entryDiagnostics?.()?.status==='failed')return '__clipslots_failed_entry';
                const doc=document.querySelector('#studio')?.contentDocument?.querySelector('#ws')?.contentDocument;
                return !!doc?.querySelector('canvas') && !/加载构件|Loading components/.test(doc?.querySelector('#status')?.textContent||'');
                """, attempts: 1200)
            }
            check(rendered, "Original editor finishes loading scene components")
            let interactive = await wait("""
            const d=window.__cloudApp?.entryDiagnostics?.();
            if(d?.status==='failed')return '__clipslots_failed_entry';
            if(d?.status!=='interactive')return false;
            if(d?.editorInit?.objects>0)return true;
            const id=window.__cloudApp?.current?.()?.id;
            if(!id || d?.editorInit?.objects!==0 || !d?.readiness?.ok)return false;
            const r=await fetch('/api/scenes?id='+encodeURIComponent(id)).then(r=>r.json());
            const g=r.data?.data?.ground;
            window.__clipslotsRegressionGround=g && {bytes:g.bytes,encoding:g.enc,encodedLength:g.data?.length};
            return g?.bytes>0 && g?.data?.length>0;
            """, attempts: 1600)
            check(interactive, "Original \(templateID) reaches interactive state with objects or complete terrain")
            let revealed = await wait("""
            const d=window.__cloudApp?.entryDiagnostics?.();
            if(d?.status==='failed')return '__clipslots_failed_entry';
            const w=document.querySelector('#studio')?.contentDocument?.querySelector('#ws')?.contentWindow;
            return d?.stages?.entryEnded>0 && w?.__workshop?.renderer?.info?.render?.frame>0;
            """, attempts: 500)
            check(revealed, "Original entry transition finishes and renderer draws scene frames")
            _ = try? await read("""
            await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
            return true;
            """)
            let contentReady = await wait("""
            if(window.__cloudApp?.entryDiagnostics?.()?.status==='failed')return '__clipslots_failed_entry';
            const w=document.querySelector('#studio')?.contentDocument?.querySelector('#ws')?.contentWindow?.__workshop;
            window.__clipslotsRegressionObjectCount=w?.objects?.length||0;
            return !!w && (window.__clipslotsRegressionObjectCount>0 || window.__clipslotsRegressionGround?.bytes>0)
              && w.objects.every(o=>!o.ph&&!o.lazyPh) && !w.heldRows?.length;
            """, attempts: 800)
            await snapshot("original-editor-dark.png")
            let sceneEvidence = try? await read("""
            const frame=document.querySelector('#studio'),outer=frame?.contentDocument,inner=outer?.querySelector('#ws'),doc=inner?.contentDocument;
            const w=inner?.contentWindow?.__workshop;
            return {frameURL:frame?.src,workspaceHidden:document.getElementById('workspace')?.hidden,
              innerURL:inner?.src,
              canvas:[...doc?.querySelectorAll('canvas')||[]].map(c=>({width:c.width,height:c.height})),
              runtime:{objects:w?.objects?.length,frame:w?.renderer?.info?.render?.frame,
                calls:w?.renderer?.info?.render?.calls,visibility:doc?.visibilityState,
                placeholders:w?.objects?.filter(o=>o.ph||o.lazyPh).length,heldRows:w?.heldRows?.length},
              status:doc?.querySelector('#status')?.textContent?.slice(0,250),
              text:doc?.body?.innerText?.slice(0,1000),
              entry:window.__cloudApp?.entryDiagnostics?.()};
            """)
            checks.append(["name": "Original editor evidence", "passed": true, "evidence": sceneEvidence ?? NSNull()])
            check(contentReady, "Original scene contains complete content without placeholders")
            if templateID == "western_backlot" && contentReady {
                let models = try? await read("""
                const w=document.querySelector('#studio').contentDocument.querySelector('#ws').contentWindow.__workshop;
                return ['kit:wb_rail_handcar','kit:wb_cable_ferry'].map(kind=>{
                  const o=w.objects.find(o=>o.kind.id===kind);let meshes=0,triangles=0;
                  o?.g.traverse(m=>{if(m.isMesh){meshes++;
                    triangles+=(m.geometry.index?.count||m.geometry.attributes.position?.count||0)/3;}});
                  return {kind,present:!!o,placeholder:!!(o?.ph||o?.lazyPh),meshes,triangles,
                    position:o?.g.position.toArray(),wid:o?.wid};
                });
                """)
                checks.append(["name": "Western procedural cover model evidence", "passed": true,
                               "evidence": models ?? NSNull()])
                check((try? await read("""
                const w=document.querySelector('#studio').contentDocument.querySelector('#ws').contentWindow.__workshop;
                return ['kit:wb_rail_handcar','kit:wb_cable_ferry'].every(kind=>{
                  const o=w.objects.find(o=>o.kind.id===kind);let triangles=0;
                  o?.g.traverse(m=>{if(m.isMesh)triangles+=(m.geometry.index?.count
                    ||m.geometry.attributes.position?.count||0)/3;});
                  return !!o&&!o.ph&&!o.lazyPh&&triangles>1000&&o.g.position.toArray().every(Number.isFinite);
                });
                """)) as? Bool == true, "Both formerly missing Western objects render complete original procedural cover geometry")
                for (kind, filename) in [("kit:wb_rail_handcar", "western-handcar.png"),
                                         ("kit:wb_cable_ferry", "western-ferry.png")] {
                    _ = try? await read("""
                    const iw=document.querySelector('#studio').contentDocument.querySelector('#ws').contentWindow;
                    const w=iw.__workshop,o=w.objects.find(o=>o.kind.id==='\(kind)');
                    const box=o.view.geometry?.boundingBox;
                    const d=o.kind.dims(o.p),p=o.g.position.clone();
                    p.y+=d.h/2;
                    w.controls.target.copy(p);
                    w.camera.position.copy(p).add(p.clone().set(d.h*2,d.h*1.2,d.h*2));
                    w.controls.update();
                    for(let i=0;i<12;i++)await new Promise(r=>iw.requestAnimationFrame(r));
                    return true;
                    """)
                    await snapshot(filename)
                }
            }
            let saved = await wait("""
            if(window.__cloudApp?.entryDiagnostics?.()?.status==='failed')return '__clipslots_failed_entry';
            const id=window.__cloudApp?.current?.()?.id;
            if(!id)return false;
            const r=await fetch('/api/scenes?id='+encodeURIComponent(id)).then(r=>r.json());
            window.__clipslotsRegressionProject=id;
            return r.data?.revision>=2 && !r.data?.data?.pending
              && r.data?.data?.objects?.length===window.__clipslotsRegressionObjectCount
              && (window.__clipslotsRegressionObjectCount>0
                || r.data?.data?.ground?.bytes===window.__clipslotsRegressionGround?.bytes);
            """, attempts: 240)
            check(saved, "Original editor automatically saves its complete \(templateID) document")
            if saved {
                let editExport = ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_EDIT_EXPORT"] == "1"
                if editExport {
                    check((try? await read("""
                    const inner=document.querySelector('#studio')?.contentDocument?.querySelector('#ws')?.contentWindow;
                    const moved=await inner?.__clipslotsMoveObject?.();
                    window.__clipslotsMoveEvidence=inner?.__clipslotsMoveEvidence;
                    window.__clipslotsEditedObject=inner?.__clipslotsMoveEvidence?.after;
                    return moved===true;
                    """)) as? Bool == true, "Original pointer drag commits movement, ground settling and undo history")
                    checks.append(["name": "Original pointer move evidence", "passed": true,
                                   "evidence": (try? await read("return window.__clipslotsMoveEvidence;")) ?? NSNull()])
                    check(await wait("""
                    const e=window.__clipslotsEditedObject,id=window.__clipslotsRegressionProject;
                    const r=await fetch('/api/scenes?id='+encodeURIComponent(id)).then(r=>r.json());
                    return r.data?.data?.objects?.some(o=>o.wid===e?.wid&&o.kind===e?.kind
                      &&o.pos?.every((p,i)=>Math.abs(p-e.pos[i])<.001))===true;
                    """, attempts: 400), "An edited object is saved by the original autosave flow")
                    let exported = try? await read("""
                    const w=document.querySelector('#studio').contentDocument.querySelector('#ws').contentWindow.__workshop;
                    const r=await w.saver.exportFile();
                    return {name:r.name,bytes:r.bytes};
                    """) as? [String: Any]
                    let exportName = exported?["name"] as? String ?? ""
                    let exportURL = report.deletingLastPathComponent().appendingPathComponent(exportName)
                    var exportData: Data?
                    if !exportName.isEmpty {
                        for _ in 0..<200 {
                            exportData = try? Data(contentsOf: exportURL)
                            if exportData != nil { break }
                            try? await Task.sleep(nanoseconds: 50_000_000)
                        }
                    }
                    let document = exportData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    check(exportData?.count == exported?["bytes"] as? Int
                          && document?["objects"] as? [[String: Any]] != nil,
                          "Original scene JSON export finishes through the native download destination")
                    checks.append(["name": "Original file export evidence", "passed": true,
                                   "evidence": ["name": exportName, "bytes": exportData?.count ?? 0]])
                }
                _ = try? await read("await window.__cloudApp.leaveProject();return true;")
                check(await wait("return !document.getElementById('home')?.hidden;"),
                      "Original editor returns to the original home")
                _ = try? await read("""
                return await window.__cloudApp.openProject(window.__clipslotsRegressionProject);
                """)
                check(await wait("""
                const d=window.__cloudApp?.entryDiagnostics?.();
                return d?.status==='interactive' && d?.stages?.entryEnded>0
                  && d?.initSource==='saved-scene'
                  && d?.editorInit?.objects===window.__clipslotsRegressionObjectCount
                  && (window.__clipslotsRegressionObjectCount>0
                    || d?.editorInit?.groundDecodeMs>0 && d?.editorInit?.groundRestoreMs>0);
                """, attempts: 500), "Original editor restores saved \(templateID) through its own unpack flow")
                let restore = try? await read("return window.__cloudApp?.entryDiagnostics?.();")
                checks.append(["name": "Original restore evidence", "passed": true, "evidence": restore ?? NSNull()])
                if editExport {
                    check((try? await read("""
                    const w=document.querySelector('#studio').contentDocument.querySelector('#ws').contentWindow.__workshop;
                    const e=window.__clipslotsEditedObject;
                    return w.snapObjects().some(o=>o.wid===e?.wid&&o.kind===e?.kind
                      &&o.pos?.every((p,i)=>Math.abs(p-e.pos[i])<.001)
                      &&Math.abs(o.rot-e.rot)<.001&&Math.abs(o.lift-e.lift)<.001);
                    """)) as? Bool == true, "Reopening the saved scene preserves the actual object move")
                }
                if let ground = try? await read("return window.__clipslotsRegressionGround;") {
                    checks.append(["name": "Original serialized terrain evidence", "passed": true, "evidence": ground])
                }
            }
        }
        checks.append(["name": "Native host paths", "passed": true, "evidence": owner.regressionHostEvidence])
        let failed = checks.filter { $0["passed"] as? Bool != true }.count
        try JSONSerialization.data(withJSONObject: ["checks": checks, "failed": failed,
                                                    "completed": true, "evidence": evidence ?? NSNull(),
                                                    "template": ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_TEMPLATE"] ?? "in_room_cafe",
                                                    "pixelEquivalenceVerified": false],
                                   options: [.sortedKeys, .prettyPrinted]).write(to: report, options: .atomic)
        window.orderOut(nil)
        withExtendedLifetime(owner) {}
        return failed
    }
}
#endif
