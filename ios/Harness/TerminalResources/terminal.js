const terminal = new Terminal({fontSize:13,scrollback:3000,theme:{background:'#171717',foreground:'#eeeeee'}});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
terminal.open(document.getElementById('terminal'));
terminal.onData(data=>window.webkit.messageHandlers.terminal.postMessage({data}));
function resize(){fit.fit();window.webkit.messageHandlers.terminal.postMessage({cols:terminal.cols,rows:terminal.rows});}
window.resizeTerminal=resize;
new ResizeObserver(resize).observe(document.body);
window.receive=(chunks,reset)=>{if(reset)terminal.reset();for(const data of chunks)terminal.write(Uint8Array.from(atob(data),c=>c.charCodeAt(0)));};
window.webkit.messageHandlers.terminal.postMessage({ready:true});
resize();
