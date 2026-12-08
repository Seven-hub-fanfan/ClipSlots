/* ClipSlots route/translation bridge around an unchanged original React component. */
import {r as React,j as jsx,k as Renderer} from "./original/vendor-react-BubnnFLy.js";
import {originalComponent} from "./original-component.mjs";

let state = {mode:"canvas",dark:true,labels:{edit:"Space",canvas:"Canvas",cinemap:"Cinemap"},hints:{}};
let motionRevision = 0;
let requestRevision = 0;
const post = message => window.webkit?.messageHandlers?.cinemap?.postMessage(message);
const listeners = new Set();
const subscribe = listener => {listeners.add(listener);return () => listeners.delete(listener);};
const current = () => state;
const useState = () => React.useSyncExternalStore(subscribe,current,current);
const motion = matchMedia("(prefers-reduced-motion: reduce)");
const motionSubscribe = fn => {motion.addEventListener("change",fn);return () => motion.removeEventListener("change",fn);};
const R = {edit:"edit",canvas:"canvas",cinemap:"cinemap"};
const Link = ({to,onClick,children,...props}) => {
  const mode=new URL(to,location.href).searchParams.get("space");
  const s=useState(), label=s.labels[mode]??mode, hint=s.hints[mode]??label;
  return jsx.jsx("a",{
  ...props,href:to,title:hint,"aria-label":hint===label?label:label+" · "+hint,onClick(event) {
    onClick?.(event);
    if (event.defaultPrevented) return;
    event.preventDefault();
    const mode = new URL(to,location.href).searchParams.get("space");
    if (Object.hasOwn(R,mode)) {
      // Select locally before the native host prepares the destination.
      // SpaceTabs keeps its original fluid geometry, timing and interruption.
      const revision = ++requestRevision;
      window.ClipSlotsCinemapNavigation.update({mode,revision});
      post({action:"workspace",mode,revision});
    }
  },children
});};
const SpaceTabs = originalComponent({
  G:() => {const s=useState();return {t:key=>s.labels[key]??key};},
  te:() => ({category:useState().mode}),
  dt:() => React.useSyncExternalStore(motionSubscribe,()=>motion.matches,()=>false),
  lt:() => () => {},
  it:Link,R
});
// This array is an original animation-effect dependency. Keep it stable.
const spaces = Object.keys(R);
// Observe the original renderer's terminal geometry without changing its
// curves, duration, bridge thickness or interruption behavior. Native page
// teardown/mounting may proceed after that frame has reached the compositor.
function Navigation() {
  const {mode} = useState();
  React.useLayoutEffect(() => {
    const revision = motionRevision;
    const group = document.querySelector("svg defs g");
    if (!group) return;
    const index = spaces.indexOf(mode), left = index * 86, right = left + 80;
    let frame = 0, finished = false;
    const observer = new MutationObserver(check);
    function check() {
      if (finished) return;
      const filled = [...group.children].filter(rect => Number(rect.getAttribute("width")) > 0);
      if (!filled.length) return;
      const start = Math.min(...filled.map(rect => Number(rect.getAttribute("x"))));
      const end = Math.max(...filled.map(rect =>
        Number(rect.getAttribute("x")) + Number(rect.getAttribute("width"))));
      if (start !== left || end !== right) return;
      finished = true;
      observer.disconnect();
      frame = requestAnimationFrame(() => post({action:"navigationMotion",active:false,mode,revision}));
    }
    observer.observe(group,{subtree:true,attributes:true,attributeFilter:["x","width"]});
    check();
    return () => {observer.disconnect();cancelAnimationFrame(frame);};
  },[mode]);
  return jsx.jsx(SpaceTabs,{label:"工作区",spaces,variant:"desktop"});
}
const renderer = Renderer.createRoot(document.getElementById("navigation-root"));
renderer.render(jsx.jsx(Navigation,{}));
window.ClipSlotsCinemapNavigation = Object.freeze({
  update(next) {
    if (Number.isInteger(next.revision)) {
      // Older native acknowledgements can arrive after another local click.
      // Apply their theme/labels but never rewind the latest selected route.
      if (next.revision < requestRevision) {
        const {mode,revision,...appearance} = next;
        next = appearance;
      } else {
        requestRevision = next.revision;
      }
    }
    const changed = Object.keys(next).some(key =>
      typeof next[key] === "object" ? JSON.stringify(next[key]) !== JSON.stringify(state[key]) : next[key] !== state[key]);
    if (!changed) return;
    if (next.mode && next.mode !== state.mode) {
      motionRevision++;
      // This precedes the workspace request, so the native host can show the
      // circular cover immediately without beginning expensive page work.
      post({action:"navigationMotion",active:true,mode:next.mode,revision:motionRevision});
    }
    state = {...state,...next};
    document.documentElement.classList.toggle("light",!state.dark);
    document.documentElement.style.colorScheme = state.dark ? "dark" : "light";
    for (const listener of listeners) listener();
  }
});
window.webkit?.messageHandlers?.cinemap?.postMessage({action:"navigationReady"});
