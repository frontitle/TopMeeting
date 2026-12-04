const {contextBridge,ipcRenderer}=require('electron');
contextBridge.exposeInMainWorld('listening',{
  onState:callback=>ipcRenderer.on('listening-state',(_,state)=>callback(state)),
  drag:phase=>ipcRenderer.send('overlay-drag',phase),
  open:()=>ipcRenderer.send('overlay-control','open'),
  end:()=>ipcRenderer.send('overlay-control','end'),
  pause:()=>ipcRenderer.send('overlay-control','pause')
});
