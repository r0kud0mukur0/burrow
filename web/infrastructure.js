import {h} from './ui.js';

export const infrastructureKinds = {repository:'Repositories',edge:'Edge & DNS',server:'Servers',service:'Services',database:'Databases',external:'External services'};
export const infrastructureLinks = {calls:'Calls',routes_to:'Routes to',runs_on:'Runs on',deploys_to:'Deploys to',stores_in:'Stores in',depends_on:'Depends on'};
export function infrastructureLayout(map) {
  const columns=Object.keys(infrastructureKinds),nodes=[];
  for(const [col,kind] of columns.entries()) {
    map.nodes.filter(n=>n.kind===kind).sort((a,b)=>a.label.localeCompare(b.label)).forEach((n,row)=>nodes.push({...n,x:col*250+20,y:row*116+56}));
  }
  const ids=new Set(nodes.map(n=>n.id));
  return {nodes,edges:map.edges.filter(e=>ids.has(e.from_id)&&ids.has(e.to_id)),width:columns.length*250,height:Math.max(240,...nodes.map(n=>n.y+110))};
}

export function infrastructureDiagram(map) {
  const layout=infrastructureLayout(map), byId=new Map(layout.nodes.map(n=>[n.id,n]));
  const root=h('div',{class:'infrastructure-map'}),details=h('div',{class:'map-card',role:'status',text:'Select a component to highlight who calls it, what it calls, and where it runs.'});
  const svg=(tag,attrs={},text)=>{const n=document.createElementNS('http://www.w3.org/2000/svg',tag);for(const [k,v] of Object.entries(attrs))n.setAttribute(k,v);if(text!==undefined)n.textContent=text;return n;};
  const canvas=svg('svg',{viewBox:`0 0 ${layout.width} ${layout.height}`,width:layout.width,height:layout.height,role:'group','aria-label':'Project infrastructure and directed connections'});
  const defs=svg('defs'),marker=svg('marker',{id:'infra-arrow',viewBox:'0 0 10 10',refX:9,refY:5,markerWidth:6,markerHeight:6,orient:'auto-start-reverse'});marker.append(svg('path',{d:'M 0 0 L 10 5 L 0 10 z',fill:'currentColor'}));defs.append(marker);canvas.append(defs);
  Object.values(infrastructureKinds).forEach((label,i)=>canvas.append(svg('text',{x:i*250+20,y:24,class:'infra-heading'},label)));
  const paths=[],cards=[];
  for(const edge of layout.edges) {
    const a=byId.get(edge.from_id),b=byId.get(edge.to_id),forward=a.x<=b.x;
    const x1=a.x+(forward?210:0),x2=b.x+(forward?0:210),y1=a.y+36,y2=b.y+36;
    const dx=Math.max(50,Math.abs(x2-x1)/2)*(forward?1:-1);
    const path=svg('path',{d:`M ${x1} ${y1} C ${x1+dx} ${y1},${x2-dx} ${y2},${x2} ${y2}`,class:'infra-connection','marker-end':'url(#infra-arrow)'});
    path.append(svg('title',{},`${a.label} → ${infrastructureLinks[edge.kind]||edge.kind} → ${b.label}${edge.note?' · '+edge.note:''}`));canvas.append(path);paths.push([edge,path]);
  }
  const select=id=>{
    const node=byId.get(id),connected=new Set([id]),edges=layout.edges.filter(e=>e.from_id===id||e.to_id===id);
    edges.forEach(e=>{connected.add(e.from_id);connected.add(e.to_id);});
    paths.forEach(([e,p])=>p.setAttribute('opacity',e.from_id===id||e.to_id===id?'1':'.12'));
    cards.forEach(([n,g])=>{g.setAttribute('opacity',connected.has(n.id)?'1':'.3');g.setAttribute('aria-pressed',String(n.id===id));});
    details.replaceChildren(h('h3',{text:node.label}),h('p',{text:node.description||'No description recorded.'}),h('p',{class:'muted small',text:`${node.basis==='observed'?'Observed':node.basis==='inferred'?'Inferred · needs verification':'Declared · not a live health check'}${node.freshness==='stale'?' · Out of date':''}`}),
      h('ul',{},...(edges.length?edges.map(e=>h('li',{text:`${byId.get(e.from_id).label} → ${infrastructureLinks[e.kind]||e.kind} → ${byId.get(e.to_id).label}${e.note?' · '+e.note:''}`})):[h('li',{text:'No connections recorded. Missing connections are unknown, not proof of isolation.'})])));
  };
  for(const node of layout.nodes) {
    const g=svg('g',{class:'infra-component',role:'button',tabindex:0,'aria-label':node.label,'aria-pressed':'false'});
    g.append(svg('rect',{x:node.x,y:node.y,width:210,height:76,rx:10}));
    const words=node.label.match(/.{1,27}(?:\s|$)|.{1,27}/g)||[node.label];
    words.slice(0,2).forEach((line,i)=>g.append(svg('text',{x:node.x+12,y:node.y+24+i*18},line.trim())));
    g.append(svg('text',{x:node.x+12,y:node.y+65,class:'infra-evidence'},node.basis==='inferred'?'Needs verification':node.basis==='observed'?'Observed':'Declared'));
    g.addEventListener('click',()=>select(node.id));g.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();select(node.id);}});canvas.append(g);cards.push([node,g]);
  }
  const picker=h('select',{'aria-label':'Select infrastructure component'},h('option',{value:'',text:'Select a component…'}),...layout.nodes.map(n=>h('option',{value:n.id,text:n.label})));
  picker.onchange=()=>{if(picker.value)select(picker.value);};
  root.append(picker,h('p',{class:'muted small',text:'Arrows show direction. Scroll the diagram sideways on smaller screens. Select a component for connection names and details.'}),h('div',{class:'infra-scroll'},canvas),details);
  return root;
}
