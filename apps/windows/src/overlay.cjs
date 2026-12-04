const {app,BrowserWindow,ipcMain,screen}=require('electron');
const path=require('node:path');

const size={width:352,height:80};
function listeningPanel(main){
  let panel,drag,backgroundTimer,active=false;
  let state={text:'',speaker:'',paused:false,duration:0,level:0,compact:false};

  function sendState(){
    if(!active)return;
    main.webContents.send('listening-state',state);
    if(panel?.isVisible())panel.webContents.send('listening-state',state);
  }
  function foreground(){
    clearTimeout(backgroundTimer);
    if(!active)return;
    // A queued focus event can arrive after the main window has already minimized.
    if(main.isMinimized() || !main.isVisible()){
      minimized();
      return;
    }
    panel?.hide();
    sendState();
  }
  function minimized(){
    clearTimeout(backgroundTimer);
    if(!active || !panel || panel.webContents.isLoading())return;
    panel.webContents.send('listening-state',state);
    if(!panel.isVisible())panel.showInactive();
  }
  function background(){
    clearTimeout(backgroundTimer);
    if(!active)return;
    // Blur precedes focus when switching between this app's windows. Allow that
    // transition, as well as transient native menus, to settle before minimizing.
    backgroundTimer=setTimeout(()=>{
      if(!active || main.isDestroyed() || main.isFocused())return;
      if(main.isMinimized() || !main.isVisible()){minimized();return;}
      if(BrowserWindow.getFocusedWindow() || !main.isEnabled() ||
         main.getChildWindows().some(w=>w.isModal() && w.isVisible()))return;
      main.minimize();
    },200);
  }
  // When a child dialog has focus the main window already lost focus. Observe
  // that dialog's later blur too, while still protecting all native modal sheets.
  app.on('browser-window-blur',background);
  main.on('focus',foreground);
  main.on('minimize',minimized);
  main.on('hide',minimized);
  ipcMain.on('overlay-drag',(event,phase)=>{
    if(!active || !panel || event.sender!==panel.webContents || !panel.isVisible())return;
    if(phase==='begin')drag={origin:screen.getCursorScreenPoint(),bounds:panel.getBounds()};
    if(phase==='finish')drag=null;
    if(phase==='move'&&drag){
      const pointer=screen.getCursorScreenPoint(),area=screen.getDisplayNearestPoint(pointer).workArea;
      const x=Math.max(area.x,Math.min(area.x+area.width-drag.bounds.width,drag.bounds.x+pointer.x-drag.origin.x));
      const y=Math.max(area.y,Math.min(area.y+area.height-drag.bounds.height,drag.bounds.y+pointer.y-drag.origin.y));
      panel.setPosition(Math.round(x),Math.round(y),false);
    }
  });
  ipcMain.on('overlay-control',(event,action)=>{
    if(!active || !panel?.isVisible() || event.sender!==panel.webContents)return;
    if(action==='open'){if(main.isMinimized())main.restore();main.show();main.focus();foreground();}
    if(action==='end')main.webContents.send('end-listening');
    if(action==='pause')main.webContents.send('toggle-listening-pause');
  });
  return {
    async show(duration,recordingOnly=false){
      active=true;
      state={text:'',speaker:'',paused:false,duration,level:0,overlap:false,levelRevision:0,compact:true,recordingOnly};
      if(!panel || panel.isDestroyed()){
        const area=screen.getDisplayMatching(main.getBounds()).workArea;
        panel=new BrowserWindow({...size,x:Math.round(area.x+area.width-size.width-18),y:Math.round(area.y+area.height-size.height-18),
          frame:false,transparent:true,resizable:false,alwaysOnTop:true,focusable:false,acceptFirstMouse:true,
          skipTaskbar:true,show:false,backgroundColor:'#00000000',webPreferences:{
            preload:path.join(__dirname,'overlay-preload.cjs'),sandbox:true,contextIsolation:true,nodeIntegration:false
          }});
        panel.on('closed',()=>{panel=null;});
        panel.webContents.setWindowOpenHandler(()=>({action:'deny'}));
        panel.webContents.on('will-navigate',event=>event.preventDefault());
        await panel.loadFile(path.join(__dirname,'overlay.html'));
      }
      if(!active)return;
      sendState();
      if(!main.isVisible() || main.isMinimized())minimized();
      else if(!main.isFocused())background();
    },
    update(patch){
      if(!active)return;
      if('level' in patch)state.levelRevision++;
      Object.assign(state,patch);sendState();
    },
    hide(){active=false;clearTimeout(backgroundTimer);drag=null;panel?.hide();},
    destroy(){active=false;clearTimeout(backgroundTimer);app.off('browser-window-blur',background);panel?.destroy();}
  };
}
module.exports={listeningPanel};
