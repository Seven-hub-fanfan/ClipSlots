import {renderProjectPreview} from './project-turntables.mjs';

let active;
window.ClipSlotsPreviewWorker={
  async run({job,id,posterOnly,lang,draft}){
    if(active)throw Error('Another preview is running');
    const owner=new AbortController();
    active={job,owner};
    document.documentElement.lang=lang==='en'?'en':'zh';
    try{
      // The dedicated WebKit session has no Horizon login bootstrap. Seed
      // its isolated storage from the same local session API as the main page.
      const response=await fetch('/api/session',{signal:owner.signal});
      const user=await response.json();
      if(!response.ok||typeof user.id!=='string'||!user.id)throw Error('Local preview session unavailable');
      localStorage.setItem('wb.currentUser',user.id);
      return await renderProjectPreview(id,{signal:owner.signal,posterOnly,draft:draft===true?job:null});
    }
    finally{active=null;}
  },
  cancel(job){
    if(active?.job===job)active.owner.abort();
  }
};
