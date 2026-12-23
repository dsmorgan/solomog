(function(){
  var D=window.SOLOMOG_DATA;
  var DUMP=window.SOLOMOG_DUMP||{};
  // Kind styles come from the product registries (products/<id>.json), in legend order. A node's
  // style key is its kindKey (kinds whose name another API group also uses), else its kind.
  // Policies with no entry of their own share "Policy".
  var KINDS=window.SOLOMOG_KINDS||{};
  function styleKey(d){return KINDS[d.kindKey]?d.kindKey:KINDS[d.kind]?d.kind:d.role==='policy'?'Policy':d.kind;}
  D.elements.forEach(function(e){if(!e.data.source)e.data.styleKey=styleKey(e.data);});
  var SWATCH={'round-rectangle':'rrect','rectangle':'','ellipse':'ellipse','diamond':'diamond','hexagon':'hex','round-tag':'tag',
    'star':'star','rhomboid':'rhomb','cut-rectangle':'cut','round-triangle':'tri','round-pentagon':'pent','barrel':'barrel','octagon':'oct'};
  function kcolor(k){return (KINDS[k]||{}).color||'#9fb0d0';}
  function kshape(k){var s=SWATCH[(KINDS[k]||{}).shape];return s==null?'ellipse':s;}
  var PRODUCTS=D.products||{agentgateway:true};
  var KSIDE={kagent:true,substrate:true};
  // A side is a view and a column of the "all" layout. Substrate shares kagent's; every product
  // with a model file has its own. A node several products use is in each of their views.
  var MODELS={}; (D.sides||[]).forEach(function(s){MODELS[s.id]=s;});
  function side(p){return KSIDE[p]?'kagent':MODELS[p]?p:'agentgateway';}
  function sidesOf(n){return (n.data('products')||[n.data('product')]).map(side);}
  function statColor(s){return s==='ok'?'#3fe08f':s==='bad'?'#ff5f7a':'#4a5578';}
  var cy=cytoscape({
    container:document.getElementById('cy'),
    elements:D.elements,
    style:[{selector:'node',style:{
        'label':'data(label)','font-size':10,'color':'#dfe6f5','text-wrap':'wrap','text-max-width':120,
        'text-valign':'bottom','text-margin-y':4,'width':26,'height':26,
        'background-color':function(n){return kcolor(n.data('styleKey'));},
        'border-width':3,'border-color':function(n){return statColor(n.data('status'));}}}
    ].concat(Object.keys(KINDS).map(function(k){
      return {selector:'node[styleKey="'+k+'"]',style:{'shape':KINDS[k].shape,'width':KINDS[k].w||26,'height':KINDS[k].h||26}};
    }),[
      // a ref whose target is not in the snapshot: same shape and color, dashed and dimmed
      {selector:'node[?ghost]',style:{'background-opacity':0.35,'border-style':'dashed','border-width':2,'opacity':0.9}},
      // other product's node, pulled into a single-product view by a cross-product edge
      {selector:'node.bridge',style:{'opacity':0.55}},
      // unused config (not reachable from any Gateway / Agent) + the anchor it clusters under
      {selector:'node.orphan',style:{'border-color':'#ffb454','border-style':'dashed','border-width':3}},
      {selector:'node[?isUnusedAnchor]',style:{'shape':'round-rectangle','background-color':'#ffb454','background-opacity':0.15,
        'border-color':'#ffb454','border-width':1,'border-style':'dashed','width':18,'height':18,
        'label':'data(label)','color':'#ffb454','font-size':11,'text-valign':'bottom','text-margin-y':4}},
      {selector:'edge[rel="unused"]',style:{'line-style':'dashed','line-color':'#7a5a2a','target-arrow-shape':'none','width':1}},
      {selector:'node:selected',style:{'border-color':'#fff','border-width':4}},
      {selector:'edge',style:{
        'label':'data(rel)','font-size':8,'color':'#8a97b0','text-background-color':'#0f1420','text-background-opacity':1,
        'width':function(e){return 1.5+Math.min(Math.max(Number(e.data('refCount')||1)-1,0),4)*.9;},
        'line-color':'#39435c','target-arrow-color':'#39435c',
        'target-arrow-shape':'triangle','curve-style':'bezier','arrow-scale':.8}},
      {selector:'edge[rel="manages"]',style:{'line-style':'dashed','line-color':'#c792ea','target-arrow-color':'#c792ea'}},
      {selector:'edge[rel="controllerName"]',style:{'line-style':'dashed','line-color':'#80cbc4','target-arrow-color':'#80cbc4'}},
      {selector:'edge[rel="gatewayClassName"], edge[rel="sandboxClass"]',style:{'line-color':'#80cbc4','target-arrow-color':'#80cbc4'}},
      {selector:'edge[rel="pod"]',style:{'line-style':'dotted'}},
      {selector:'edge[rel="config"]',style:{'line-style':'dotted','line-color':'#c792ea','target-arrow-color':'#c792ea'}},
      // cross-product traffic: kagent → agentgateway route, agentgateway backend → kagent
      {selector:'edge[?cross]',style:{'line-style':'dashed','line-color':'#ff9e64','target-arrow-color':'#ff9e64','color':'#ff9e64','width':2}}
    ]),
    layout:{name:'grid'}
  });

  // ── visibility: view (product) × unused toggle × aux toggle ──────────────────
  var STATE={view:'all',unused:false,aux:false};
  var SIDE_IDS=['agentgateway','kagent'].concat((D.sides||[]).map(function(s){return s.id;}));
  var SIDES={};
  cy.nodes().forEach(function(n){ if(n.data('product')) sidesOf(n).forEach(function(s){SIDES[s]=true;}); });
  var MANY=Object.keys(SIDES).length>1;
  function passesToggles(n){
    if(n.data('isUnusedAnchor')) return STATE.unused;
    if(n.data('orphan')&&!STATE.unused) return false;
    if(n.data('aux')&&!STATE.aux) return false;
    return true;
  }
  function applyVisibility(){
    cy.batch(function(){
      cy.nodes().removeClass('bridge');
      var shown={};
      cy.nodes().forEach(function(n){
        var inView=STATE.view==='all'||sidesOf(n).indexOf(STATE.view)>=0;
        if(inView&&passesToggles(n)) shown[n.id()]=true;
      });
      // single-product view: pull in the far end of each cross-product edge as a bridge
      if(STATE.view!=='all'){
        cy.edges('[?cross]').forEach(function(e){
          var s=e.source(), t=e.target();
          if(shown[s.id()]&&!shown[t.id()]&&passesToggles(t)){shown[t.id()]=true;t.addClass('bridge');}
          else if(shown[t.id()]&&!shown[s.id()]&&passesToggles(s)){shown[s.id()]=true;s.addClass('bridge');}
        });
      }
      // A Service or missing object that only hidden config refers to would float on its own.
      cy.nodes().forEach(function(n){
        if(!shown[n.id()]||!MODELS[n.data('product')]||!(n.data('ghost')||n.data('kind')==='Service')) return;
        var near=n.neighborhood('node');
        if(near.length&&!near.filter(function(m){return shown[m.id()];}).length) delete shown[n.id()];
      });
      cy.nodes().forEach(function(n){ if(shown[n.id()]) n.show(); else n.hide(); });
      cy.edges().forEach(function(e){
        if(shown[e.source().id()]&&shown[e.target().id()]) e.show(); else e.hide();
      });
    });
    renderLegend();
  }

  // Hierarchical layout per product side, then the sides placed left→right. Per-side layout keeps
  // each product's tree readable; cross edges simply span the gap. In a single-product view the
  // bridge nodes join that side's layout so they sit next to what references them.
  function relayout(){
    var vis=cy.nodes(':visible');
    var groups;
    if(STATE.view==='all'&&MANY){
      groups=SIDE_IDS.map(function(s){return vis.filter(function(n){return side(n.data('product'))===s;});});
    } else groups=[vis];
    var x=0;
    groups.forEach(function(nodes){
      if(!nodes.length) return;
      var eles=nodes.union(nodes.edgesWith(nodes).filter(':visible'));
      // Roots: Gateways (agentgateway) and kagent controllers. Substrate is deliberately NOT a
      // root — it is kagent's runtime layer, so it lands below the Harnesses that select its
      // pools (a second root would hoist pools/pods up beside the Agents and tangle the tree).
      // Substrate-only cluster: fall back to its controller.
      function ctl(p){return function(n){return n.data('kind')==='Deployment'&&n.data('role')==='controlplane'&&!n.data('aux')&&n.data('product')===p;};}
      // bridge nodes (the other product's end of a cross edge) are never roots
      var roots=nodes.filter(function(n){return !n.hasClass('bridge')&&(n.data('isUnusedAnchor')||(MODELS[n.data('product')]?n.data('root'):n.data('kind')==='Gateway'||ctl('kagent')(n)));});
      if(!roots.filter(function(n){return !n.data('isUnusedAnchor');}).length) roots=roots.union(nodes.filter(function(n){return !n.hasClass('bridge')&&ctl('substrate')(n);}));
      // No Gateway and no controller (a file render of routes or Agents): root on those objects.
      if(!roots.filter(function(n){return !n.data('isUnusedAnchor');}).length){
        roots=roots.union(nodes.filter(function(n){
          return !n.hasClass('bridge')&&!n.data('ghost')&&(n.data('kind')==='HTTPRoute'||n.data('kind')==='Agent'||n.data('kind')==='SandboxAgent');
        }));
      }
      eles.layout({name:'breadthfirst',directed:false,roots:roots.length?roots:undefined,
        spacingFactor:1.3,padding:30,avoidOverlap:true,animate:false}).run();
      var bb=nodes.boundingBox();
      nodes.shift({x:x-bb.x1,y:-bb.y1});
      x+=bb.w+220;
    });
    cy.fit(cy.elements(':visible'),40);
  }

  // Unused detection.
  //  agentgateway: config (route/backend/policy) not reachable from any Gateway — undirected,
  //    since policies point AT what they attach to.
  //  kagent: config no Agent (or SandboxTemplate) reaches by following references outward —
  //    directed, so an unused template that points at a used ModelConfig is still unused.
  //  product models: nodes flagged config that no root reaches. Traffic flows source → target, except
  //    over an edge flagged up (parentRef, targetRef), where the source attaches to its target. So
  //    an unattached route that shares a backend with a used one still counts as unused.
  function modelOrphans(id){
    var hit={}, fr=cy.nodes('[?root]').filter(function(n){return side(n.data('product'))===id;}).toArray();
    fr.forEach(function(n){hit[n.id()]=true;});
    while(fr.length){
      var n=fr.pop();
      n.connectedEdges().forEach(function(e){
        if(e.data('cross')) return;
        var m=e.data('up')?e.source():e.target();
        if(m.id()!==n.id()&&!hit[m.id()]&&sidesOf(m).indexOf(id)>=0){hit[m.id()]=true;fr.push(m);}
      });
    }
    return cy.nodes('[?config]').filter(function(n){return side(n.data('product'))===id&&!n.data('ghost')&&!hit[n.id()];}).toArray();
  }
  function markOrphans(){
    var agw={}, fr=cy.nodes('[kind="Gateway"]').filter(function(n){return !MODELS[n.data('product')];}).toArray();
    fr.forEach(function(g){agw[g.id()]=true;});
    while(fr.length){
      fr.pop().connectedEdges().filter(function(e){return !e.data('cross');}).connectedNodes().forEach(function(m){
        if(!agw[m.id()]&&m.data('product')==='agentgateway'){agw[m.id()]=true;fr.push(m);}
      });
    }
    var kr={}; fr=cy.nodes('[kind="Agent"], [kind="SandboxAgent"], [kind="SandboxTemplate"]').toArray();
    fr.forEach(function(a){kr[a.id()]=true;});
    while(fr.length){
      fr.pop().outgoers('edge').filter(function(e){return !e.data('cross');}).targets().forEach(function(m){
        if(!kr[m.id()]){kr[m.id()]=true;fr.push(m);}
      });
    }
    var KORPH={AgentTemplate:1,Harness:1,AgentHarness:1,ModelConfig:1,RemoteMCPServer:1,MCPServer:1,WorkerPool:1};
    var groups={agentgateway:[],kagent:[]};
    Object.keys(MODELS).forEach(function(id){groups[id]=modelOrphans(id);});
    cy.nodes().forEach(function(n){
      var k=n.data('kind');
      if(n.data('product')==='agentgateway'){
        if((k==='HTTPRoute'||k==='GRPCRoute'||k==='Backend'||k==='Service'||k==='ServiceEntry'
          ||k==='ListenerSet'||k==='EnterpriseListenerSet'||k==='AgentgatewayModel'
          ||k==='EnterpriseIdentityConfig'||k==='AgentgatewayParameters'||k==='EnterpriseAgentgatewayParameters'
          ||k==='AuthConfig'||k==='RateLimitConfig'||k==='WAFPolicy'
          ||n.data('role')==='policy'||n.data('role')==='side')&&!agw[n.id()]&&!n.data('ghost')) groups.agentgateway.push(n);
      } else if(KSIDE[n.data('product')]&&KORPH[k]&&!kr[n.id()]&&!n.data('missing')) groups.kagent.push(n);
    });
    Object.keys(groups).forEach(function(p){
      var o=groups[p]; if(!o.length) return;
      var anchor='__unused_'+p;
      cy.add({group:'nodes',data:{id:anchor,label:'⚠ unused',isUnusedAnchor:true,product:p}});
      o.forEach(function(n){
        n.addClass('orphan'); n.data('orphan',true);
        cy.add({group:'edges',data:{id:'ue_'+n.id(),source:anchor,target:n.id(),rel:'unused'}});
      });
    });
  }

  function esc(s){return String(s).replace(/[&<>]/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;'}[c];});}
  function row(k,v){return '<tr><td class="key">'+esc(k)+'</td><td>'+v+'</td></tr>';}
  // Minimal, safe YAML syntax highlighter (best-effort colour; never breaks layout).
  function hlYaml(s){
    return esc(s).split('\n').map(function(l){
      if(/^\s*#/.test(l)) return '<span class="yc">'+l+'</span>';
      var m=l.match(/^(\s*)(- )?([^\s:][^:]*)(:)(\s*)(.*)$/);
      if(m){
        var v=m[6], vh='';
        if(v!==''){
          if(/^#/.test(v)) vh='<span class="yc">'+v+'</span>';
          else if(/^(true|false|null|~|-?\d+(\.\d+)?)$/.test(v)) vh='<span class="yn">'+v+'</span>';
          else vh='<span class="ys">'+v+'</span>';
        }
        return m[1]+(m[2]?'<span class="yd">- </span>':'')+'<span class="yk">'+m[3]+'</span>'+m[4]+m[5]+vh;
      }
      var li=l.match(/^(\s*)(- )(.*)$/);
      if(li) return li[1]+'<span class="yd">- </span><span class="ys">'+li[3]+'</span>';
      return l;
    }).join('\n');
  }
  var CUR=null;  // current node's YAML {raw, clean, cleanBy}
  function loadedLabel(l){
    if(l==='true') return {cls:'ok', text:'loaded in proxy'};
    if(l==='false') return {cls:'bad', text:'not in proxy'};
    return null;
  }
  function who(n){return esc((n.data('kind')||n.data('role')||'component')+' '+n.data('name'));}
  var STRUCTURAL={manages:1,pod:1,unused:1,config:1,controllerName:1,gatewayClassName:1};
  function render(n){
    var d=n.data(), det=d.detail||{}, s=d.status||'na';
    var prod=d.product?esc((d.products||[d.product]).join(' + '))+' · ':'';
    var h='<div class="k">'+prod+esc(d.kind)+'</div><div class="name">'+esc(d.name)+'</div>';
    h+='<span class="badge '+s+'">'+(s==='ok'?'✓ active':s==='bad'?'✗ inactive':'—')+'</span>';
    var ld=loadedLabel(d.loaded);
    if(ld) h+='<span class="badge '+ld.cls+'">'+ld.text+'</span>';
    if(d.orphan) h+='<div class="hint" style="color:#ffb454;margin-top:6px">⚠ unused — '
      +(MODELS[d.product]?esc(MODELS[d.product].unusedNote||'no root of this product reaches it (applied, but not wired in)')
        :KSIDE[d.product]?'no Agent references this (applied, but nothing uses it)':'not reachable from any Gateway (applied, but not wired in)')+'</div>';
    if(d.ghost||d.missing) h+='<div class="hint" style="margin-top:6px">'+(D.fileMode?'Referenced, but not in this input.':'Referenced, but not in the cluster.')+'</div>';
    if(n.hasClass('bridge')) h+='<div class="hint" style="margin-top:6px">shown from the '+esc(side(d.product))+' side because a cross-product edge reaches it — switch to “all” for its full context</div>';
    if(d.loaded==='false' && s==='ok')
      h+='<div class="hint" style="color:#ffb454;margin-top:6px">⚠ CR status is active but this resource is not in the proxy /config_dump</div>';
    h+='<table>'+row('namespace',esc(d.ns||'-'));
    if(d.loaded && d.loaded!=='na')
      h+=row('loaded in proxy', d.loaded==='true'?'yes':'no');
    Object.keys(det).forEach(function(k){
      var v=det[k]; if(v==null) return;
      if(Array.isArray(v)) v=v.length?v.map(esc).join('<br>'):'—';
      else v=esc(v===''?'—':v);
      h+=row(k,v);
    });
    // who points at this node (excluding structural control-plane edges)
    var refs=n.incomers('edge').filter(function(e){return !STRUCTURAL[e.data('rel')];});
    if(refs.length&&(d.kind!=='Gateway'||MODELS[d.product])){
      var total=0, by=[];
      refs.forEach(function(e){
        var count=Number(e.data('refCount')||1), rel=e.data('relation')||e.data('rel');
        total+=count;
        by.push(who(e.source())+' — '+esc(rel+(count>1?' ×'+count:'')));
      });
      h+=row('references',esc(total));
      h+=row('referenced by',by.join('<br>'));
    }
    var cross=n.outgoers('edge').filter(function(e){return e.data('cross');});
    if(cross.length) h+=row('cross-product',cross.map(function(e){return esc(e.data('rel'))+' → '+who(e.target());}).join('<br>'));
    h+='</table>';
    if(D.fileMode){
      if(!d.ghost && d.origin) h+='<div class="k">source</div><pre id="kc">'+esc(d.origin)+'</pre>';
    }else{
      h+='<div class="k">kubectl</div><pre id="kc">'+esc(d.kubectl)+'</pre>';
      h+='<button onclick="solomogCopy(\'kc\')">Copy kubectl</button><div class="hint" id="cpm"></div>';
    }
    CUR=(window.SOLOMOG_YAML||{})[d.id]||null;
    if(CUR){
      h+='<div class="tabs">'
        +'<button class="tab active" id="tab-clean" onclick="solomogTab(\'clean\')">clean</button>'
        +'<button class="tab" id="tab-raw" onclick="solomogTab(\'raw\')">raw</button>'
        +'<button class="tab mini" onclick="solomogCopy(\'yaml\')">copy YAML</button></div>';
      h+='<pre class="yaml" id="yaml"></pre><div class="hint" id="ypm"></div>';
    }
    document.getElementById('detail').innerHTML=h;
    if(CUR) solomogTab('clean');
  }
  function renderDump(){
    var s=DUMP.summary||{}, gws=DUMP.gateways||{}, keys=Object.keys(gws);
    var h='<div class="k">proxy config_dump</div><div class="name">runtime snapshot</div>';
    if(!keys.length){
      h+='<div class="empty">No /config_dump fetched (no agentgateway, DUMP=false, or admin :15000 unreachable). Version may still come from the image tag.</div>';
      if(D.version) h+='<table>'+row('version',esc(D.version))
        +row('source',esc(D.versionSource||'—'))+'</table>';
      document.getElementById('detail').innerHTML=h;
      return;
    }
    h+='<table>'
      +row('version',esc(DUMP.version||D.version||'—'))
      +row('source',esc(DUMP.versionSource||D.versionSource||'—'))
      +(DUMP.gitRevision?row('git revision',esc(DUMP.gitRevision)):'')
      +row('gateways dumped',esc(String(s.gateways!=null?s.gateways:keys.length)))
      +row('binds',esc(String(s.binds!=null?s.binds:0)))
      +row('routes (in binds)',esc(String(s.routes!=null?s.routes:0)))
      +row('backends',esc(String(s.backends!=null?s.backends:0)))
      +row('policies',esc(String(s.policies!=null?s.policies:0)))
      +'</table>';
    h+='<div class="k">gateways</div><pre>'+esc(keys.join('\n'))+'</pre>';
    h+='<button id="dl-dump">Download JSON</button><div class="hint" id="dpm"></div>';
    h+='<div class="hint" style="margin-top:10px">CR graph is primary; dump marks which routes/backends/policies the proxy actually loaded.</div>';
    document.getElementById('detail').innerHTML=h;
    document.getElementById('dl-dump').onclick=function(){
      try{
        var blob=new Blob([JSON.stringify(DUMP,null,2)],{type:'application/json'});
        var a=document.createElement('a');
        a.href=URL.createObjectURL(blob);
        a.download='solomog-config_dump-'+(D.cluster||'cluster')+'.json';
        document.body.appendChild(a); a.click(); document.body.removeChild(a);
        setTimeout(function(){URL.revokeObjectURL(a.href);},1000);
        document.getElementById('dpm').innerText='download started ✓';
      }catch(e){ document.getElementById('dpm').innerText='download failed'; }
    };
  }
  window.solomogTab=function(which){
    if(!CUR)return;
    var txt=which==='raw'?CUR.raw:(CUR.clean||CUR.raw);
    document.getElementById('yaml').innerHTML=hlYaml(txt||'(empty)');
    var tc=document.getElementById('tab-clean'), tr=document.getElementById('tab-raw');
    tc.className='tab'+(which==='clean'?' active':''); tr.className='tab'+(which==='raw'?' active':'');
    document.getElementById('ypm').innerText = which==='clean'
      ? (CUR.clean?('cleaned via '+CUR.cleanBy+' — ready to apply/bundle'):('clean unavailable — showing raw'))
      : 'full manifest as fetched';
  };
  window.solomogCopy=function(id){
    id=id||'kc';
    var el=document.getElementById(id); if(!el)return;
    var t=el.innerText, m=document.getElementById(id==='yaml'?'ypm':'cpm');
    function done(msg){ if(m) m.innerText=msg; }
    function fallback(){  // works from file:// where navigator.clipboard may be unavailable
      try{var ta=document.createElement('textarea');ta.value=t;ta.style.position='fixed';ta.style.opacity='0';
        document.body.appendChild(ta);ta.select();var ok=document.execCommand('copy');document.body.removeChild(ta);
        done(ok?'copied ✓':'press ⌘C to copy');}catch(e){done('press ⌘C to copy');}
    }
    if(navigator.clipboard&&navigator.clipboard.writeText){
      navigator.clipboard.writeText(t).then(function(){done('copied ✓');},fallback);
    }else fallback();
  };
  cy.on('tap','node',function(e){ if(e.target.data('isUnusedAnchor'))return; render(e.target); });
  var EMPTY='<div class="empty">Click a node to inspect it'+((SIDES.agentgateway&&!D.fileMode)?', or open the dump panel.':'.')+'</div>';
  document.getElementById('detail').innerHTML=EMPTY;
  cy.on('tap',function(e){if(e.target===cy){document.getElementById('detail').innerHTML=EMPTY;}});
  document.getElementById('show-dump').addEventListener('click',function(){cy.nodes().unselect();renderDump();});

  // legend — only the kinds in the current view, each with its canvas SHAPE + fill colour; then
  // the plane grouping the colours encode; then status as a ring (status is the node BORDER).
  var ORDER=Object.keys(KINDS);
  function sw(shape,color){return '<i class="'+shape+'" style="background:'+color+'"></i>';}
  function ring(color){return '<i class="ring" style="border-color:'+color+'"></i>';}
  function renderLegend(){
    var present={}, hasCross=false, hasMissing=false;
    cy.nodes(':visible').forEach(function(n){
      if(n.data('isUnusedAnchor')) return;
      present[n.data('styleKey')]=true;
      if(n.data('missing')||n.data('ghost')) hasMissing=true;
    });
    hasCross=cy.edges('[?cross]').filter(':visible').length>0;
    var kinds=ORDER.filter(function(k){return present[k];});
    var h=kinds.map(function(k){return '<span>'+sw(kshape(k),kcolor(k))+esc(KINDS[k].label||k)+'</span>';}).join('')
      +'<br><b style="color:#8a97b0">planes:</b> '
      +'<span>'+sw('rrect',kcolor('Gateway'))+'data (Gateway, Pod)</span>'
      +'<span>'+sw('rrect',kcolor('Deployment'))+'control (Deployment)</span>'
      +'<span>'+sw('tag',kcolor('GatewayClass'))+'class</span>'
      +'<br><b style="color:#8a97b0">status (border):</b> '
      +'<span>'+ring('#3fe08f')+'active</span><span>'+ring('#ff5f7a')+'inactive</span>'
      +'<span><i class="ring dash" style="border-color:#ffb454"></i>unused</span>'
      +(hasMissing?'<span><i class="ring dash" style="border-color:#9fb0d0"></i>'+(D.fileMode?'not in this input':'not in the cluster')+'</span>':'')
      +'<br><b style="color:#8a97b0">edges:</b> ×N + thicker line = repeated use'
      +(hasCross?' · <span style="color:#ff9e64">- - cross-product traffic</span>':'');
    document.getElementById('legend').innerHTML=h;
  }

  // view switch — only when both sides have something to show
  function setView(v){
    STATE.view=v;
    Array.prototype.forEach.call(document.querySelectorAll('#views button'),function(b){
      b.className=b.getAttribute('data-view')===v?'on':'';
    });
    applyVisibility(); relayout();
  }
  // One button per product side that is actually on the cluster (plus "all" when there are
  // two or more) — an agentgateway-only graph never advertises an empty kagent view.
  var VIEWS=[
    {id:'agentgateway',label:'agentgateway'},
    {id:'kagent',label:PRODUCTS.kagent?(PRODUCTS.substrate?'kagent · substrate':'kagent'):'substrate'}
  ].concat(D.sides||[]).filter(function(v){return SIDES[v.id];});
  if(VIEWS.length>1){
    VIEWS.push({id:'all',label:'all'});
    document.getElementById('views').innerHTML='view '+VIEWS.map(function(v){
      return '<button data-view="'+v.id+'"'+(v.id===STATE.view?' class="on"':'')+'>'+esc(v.label)+'</button>';
    }).join('');
    Array.prototype.forEach.call(document.querySelectorAll('#views button'),function(b){
      b.addEventListener('click',function(){setView(b.getAttribute('data-view'));});
    });
  } else document.getElementById('views').style.display='none';
  if(!SIDES.agentgateway || D.fileMode) document.getElementById('show-dump').style.display='none';

  // A file render with no Gateway would hide every route behind the unused toggle.
  if(D.fileMode){
    var realGw=0;
    cy.nodes('[kind="Gateway"], [?root]').forEach(function(n){ if(!n.data('ghost')) realGw++; });
    if(!realGw){ STATE.unused=true; document.getElementById('unused').checked=true; }
  }

  // controls
  document.getElementById('unused').addEventListener('change',function(e){STATE.unused=e.target.checked;applyVisibility();relayout();});
  document.getElementById('aux').addEventListener('change',function(e){STATE.aux=e.target.checked;applyVisibility();relayout();});
  document.getElementById('relayout').addEventListener('click',relayout);
  markOrphans();      // flag + cluster config nothing uses
  applyVisibility();  // unused config + aux control-plane services hidden by default
  relayout();
  // deep-link: opening #<node-id> selects that node (shareable link to a resource's panel)
  function pickFromHash(){
    var id=decodeURIComponent((location.hash||'').slice(1));if(!id)return;
    if(id==='dump'){renderDump();return;}
    var n=cy.getElementById(id);
    if(n&&n.length){
      var changed=false;
      if(n.data('orphan')&&!STATE.unused){document.getElementById('unused').checked=true;STATE.unused=true;changed=true;}
      if(n.data('aux')&&!STATE.aux){document.getElementById('aux').checked=true;STATE.aux=true;changed=true;}
      if(STATE.view!=='all'&&sidesOf(n).indexOf(STATE.view)<0){setView('all');changed=false;}
      if(changed){applyVisibility();relayout();}
      render(n);n.select();
    }
  }
  window.addEventListener('hashchange',pickFromHash); pickFromHash();
  // resizable side panel — drag the grip; cy re-fits its canvas to the new width
  var grip=document.getElementById('grip'), sidep=document.getElementById('side'), dragging=false;
  grip.addEventListener('mousedown',function(e){dragging=true;grip.classList.add('drag');document.body.style.userSelect='none';e.preventDefault();});
  window.addEventListener('mousemove',function(e){
    if(!dragging)return;
    var w=Math.max(300,Math.min(window.innerWidth-e.clientX-3, window.innerWidth*0.88));
    sidep.style.flexBasis=w+'px'; cy.resize();
  });
  window.addEventListener('mouseup',function(){if(dragging){dragging=false;grip.classList.remove('drag');document.body.style.userSelect='';cy.resize();}});
})();
