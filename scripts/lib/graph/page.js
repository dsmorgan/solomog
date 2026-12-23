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
  function statColor(s){return s==='ok'?'#3fe08f':s==='bad'?'#ff5f7a':s==='warn'?'#ffe45c':'#4a5578';}
  // Kubernetes names have no spaces to wrap at, so break a long one after a hyphen or dot.
  function wrapped(label){
    return String(label==null?'':label).split('\n').map(function(line){
      if(line.length<=24) return line;
      var out=[''];
      line.split(/([-.\/ ])/).forEach(function(p){
        if(out[out.length-1].length+p.length>22&&p.length>1&&out[out.length-1]) out.push(p); else out[out.length-1]+=p;
      });
      return out.join('\n');
    }).join('\n');
  }
  var cy=cytoscape({
    container:document.getElementById('cy'),
    elements:D.elements,
    style:[{selector:'node',style:{
        'label':function(n){return wrapped(n.data('label'));},'font-size':10,'color':'#dfe6f5','text-wrap':'wrap','text-max-width':150,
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
      // unused config that a controller also rejected keeps its status color
      {selector:'node.orphan[status="bad"], node.orphan[status="warn"]',style:{'border-color':function(n){return statColor(n.data('status'));}}},
      // on the path of what the filter matched, but not a match itself
      {selector:'node.context',style:{'opacity':0.6}},
      // one node that stands for many look-alikes
      {selector:'node[?isGroup]',style:{'border-style':'double','border-width':7,'font-weight':'bold'}},
      {selector:'node[?isUnusedAnchor]',style:{'shape':'round-rectangle','background-color':'#ffb454','background-opacity':0.15,
        'border-color':'#ffb454','border-width':1,'border-style':'dashed','width':18,'height':18,
        'label':'data(label)','color':'#ffb454','font-size':11,'text-valign':'bottom','text-margin-y':4}},
      {selector:'edge[rel="unused"]',style:{'line-style':'dashed','line-color':'#7a5a2a','target-arrow-shape':'none','width':1}},
      {selector:'node:selected',style:{'border-color':'#fff','border-width':4}},
      {selector:'edge',style:{
        'label':'data(rel)','font-size':8,'color':'#8a97b0','text-background-color':'#0f1420','text-background-opacity':1,
        'width':function(e){return 1.5+Math.min(Math.max(Number(e.data('refCount')||1)-1,0),4)*.9;},
        'line-color':'#39435c','target-arrow-color':'#39435c',
        'target-arrow-shape':'triangle','curve-style':'bezier','arrow-scale':.8,
        'text-margin-x':function(e){return e.scratch('lx')||0;},'text-margin-y':function(e){return e.scratch('ly')||0;}}},
      // tidy() bends an edge that would run through a node, and hides a label that has no free spot
      {selector:'edge.bow',style:{'curve-style':'unbundled-bezier','control-point-weights':0.5,
        'control-point-distances':function(e){return e.scratch('bow')||0;}}},
      {selector:'edge.crowded',style:{'text-opacity':0,'text-background-opacity':0}},
      {selector:'edge[rel="manages"]',style:{'line-style':'dashed','line-color':'#c792ea','target-arrow-color':'#c792ea'}},
      {selector:'edge[rel="controllerName"]',style:{'line-style':'dashed','line-color':'#80cbc4','target-arrow-color':'#80cbc4'}},
      {selector:'edge[rel="gatewayClassName"], edge[rel="sandboxClass"]',style:{'line-color':'#80cbc4','target-arrow-color':'#80cbc4'}},
      {selector:'edge[rel="pod"]',style:{'line-style':'dotted'}},
      {selector:'edge[rel="config"]',style:{'line-style':'dotted','line-color':'#c792ea','target-arrow-color':'#c792ea'}},
      // cross-product traffic: kagent → agentgateway route, agentgateway backend → kagent
      {selector:'edge[?cross]',style:{'line-style':'dashed','line-color':'#ff9e64','target-arrow-color':'#ff9e64','color':'#ff9e64','width':2}},
      // selection: the path stays, everything else fades
      {selector:'.faded',style:{'opacity':0.13}},
      {selector:'edge.path',style:{'width':3,'opacity':1,'text-opacity':1,'text-background-opacity':1,'color':'#e6ebf5','z-index':9}}
    ]),
    layout:{name:'grid'}
  });

  // ── visibility: view (product) × unused toggle × aux toggle ──────────────────
  var STATE={views:[],unused:false,aux:false,filter:D.filter||'',collapse:true};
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
  function inView(n){return !STATE.views.length||sidesOf(n).some(function(s){return STATE.views.indexOf(s)>=0;});}
  function applyVisibility(){
    unhighlight();
    cy.remove('node[?isGroup]'); REP={};
    cy.batch(function(){
      cy.nodes().removeClass('bridge context');
      var shown={};
      cy.nodes().forEach(function(n){
        if(inView(n)&&passesToggles(n)) shown[n.id()]=true;
      });
      // not every product: pull in the far end of each cross-product edge as a bridge
      if(STATE.views.length){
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
      if(terms().length) shown=applyFilter(shown);
      if(STATE.collapse) shown=groupLookAlikes(shown);
      cy.nodes().forEach(function(n){ if(shown[n.id()]) n.show(); else n.hide(); });
      cy.edges().forEach(function(e){
        if(shown[e.source().id()]&&shown[e.target().id()]) e.show(); else e.hide();
      });
    });
    document.getElementById('collapse-label').style.display=(STATE.collapse&&!Object.keys(REP).length)?'none':'';
    renderLegend();
  }

  // ── paths: what a node's traffic passes through ──────────────────────────────
  // Traffic runs source → target, or target → source on an "up" edge (parentRef, targetRef), where the
  // source attaches to its target. A path is everything upstream of a node, everything downstream, the
  // policies attached along the way, and the control plane of its Gateways. Control-plane edges aren't
  // walked, because one controller would connect every Gateway to every other.
  var STRUCTURAL={manages:1,pod:1,unused:1,config:1,controllerName:1,gatewayClassName:1};
  var CHAIN={gatewayClassName:1,controllerName:1,manages:1,extension:1,unused:1,permits:1};
  function relOf(e){return e.data('relation')||e.data('rel');}
  function isUp(e){return !!e.data('up')||/^(parentRef|targetRef)/.test(relOf(e));}
  // What an Istio policy without a selector applies to: workloads and their Services in its namespace, or,
  // from the root namespace, everything in the mesh that istiod configures.
  var WIDE={'namespace policy':1,'mesh policy':1}, WORK={Service:1,Deployment:1,DaemonSet:1,Pod:1,WorkloadEntry:1};
  function governed(p){
    var out=[];
    p.outgoers('edge').forEach(function(e){
      if(relOf(e)==='namespace policy') out=out.concat(cy.nodes().filter(function(m){return WORK[m.data('kind')]&&m.data('ns')===p.data('ns')&&m.data('role')!=='controlplane';}).toArray());
      if(relOf(e)==='mesh policy') out=out.concat(e.target().outgoers('edge').filter(function(x){return relOf(x)==='mesh'||relOf(x)==='manages';}).targets().toArray());
    });
    return out;
  }
  function pathOf(seeds,ok){
    var nodes={}, edges={};
    function walk(from,dir,follow){   // dir 1 is downstream, -1 is upstream
      var todo=from.slice(), seen={};
      todo.forEach(function(n){seen[n.id()]=true;nodes[n.id()]=true;});
      while(todo.length){
        var n=todo.pop();
        n.connectedEdges().forEach(function(e){
          if(CHAIN[relOf(e)]) return;
          var out=e.source().id()===n.id(), m=out?e.target():e.source();
          if(!ok(m.id())||(out!==isUp(e))!==(dir===1)||(follow&&!follow(e))) return;
          edges[e.id()]=true;
          if(!seen[m.id()]){seen[m.id()]=true;nodes[m.id()]=true;todo.push(m);}
        });
      }
    }
    function eachNode(f){Object.keys(nodes).forEach(function(id){f(cy.getElementById(id));});}
    var grants=seeds.filter(function(n){return n.data('role')==='grant';});
    seeds=seeds.filter(function(n){return n.data('role')!=='grant';});
    var start=seeds.slice();
    // A policy affects its targets, so their paths are its path.
    seeds.forEach(function(n){
      if(n.data('role')!=='policy') return;
      n.outgoers('edge').forEach(function(e){if(isUp(e)&&relOf(e)!=='namespace policy'&&ok(e.target().id())&&relOf(e)!=='mesh policy') start.push(e.target());});
      start=start.concat(governed(n).filter(function(m){return ok(m.id());}));
    });
    walk(start,-1); walk(start,1);
    eachNode(function(n){
      n.incomers('edge').forEach(function(e){
        if(e.source().data('role')!=='policy'||!isUp(e)||relOf(e)==='namespace policy'||!ok(e.source().id())) return;
        edges[e.id()]=true;
        walk([e.source()],1,function(x){return !isUp(x);});
      });
    });
    eachNode(function(n){
      n.incomers('edge').forEach(function(e){if(relOf(e)==='manages'&&ok(e.source().id())){edges[e.id()]=true;nodes[e.source().id()]=true;}});
      n.outgoers('edge').forEach(function(e){
        if(relOf(e)!=='gatewayClassName'||!ok(e.target().id())) return;
        edges[e.id()]=true; nodes[e.target().id()]=true;
        e.target().outgoers('edge').forEach(function(x){
          if((relOf(x)==='controllerName'||relOf(x)==='parametersRef')&&ok(x.target().id())){edges[x.id()]=true;nodes[x.target().id()]=true;}
        });
      });
    });
    // Istio policies for a namespace or the mesh hang from istiod, but they govern workloads on the path.
    cy.nodes('[role="policy"]').forEach(function(p){
      if(!ok(p.id())||nodes[p.id()]&&seeds.indexOf(p)<0) return;
      var on=seeds.indexOf(p)>=0||governed(p).some(function(m){return nodes[m.id()];});
      if(on) p.outgoers('edge').forEach(function(e){
        if(WIDE[relOf(e)]&&ok(e.target().id())){nodes[p.id()]=nodes[e.target().id()]=true;edges[e.id()]=true;}
      });
    });
    // A ReferenceGrant names namespaces. Its path is the routes it allows and their edges to the target.
    function pairs(g){return (g.data('uses')||[]).map(function(u){return {from:REP[u.from]||u.from,to:REP[u.to]||u.to};});}
    grants.forEach(function(g){
      nodes[g.id()]=true;
      g.outgoers('edge').forEach(function(e){if(ok(e.target().id())){edges[e.id()]=true;nodes[e.target().id()]=true;}});
      pairs(g).forEach(function(u){
        if(!ok(u.from)||!ok(u.to)) return;
        nodes[u.from]=true; nodes[u.to]=true;
        cy.getElementById(u.from).edgesTo(cy.getElementById(u.to)).forEach(function(e){edges[e.id()]=true;});
      });
    });
    cy.nodes('[role="grant"]').forEach(function(g){
      if(!ok(g.id())||nodes[g.id()]||!pairs(g).some(function(u){return nodes[u.from]&&nodes[u.to];})) return;
      nodes[g.id()]=true;
      g.outgoers('edge').forEach(function(e){if(nodes[e.target().id()]) edges[e.id()]=true;});
    });
    return {nodes:nodes,edges:edges};
  }
  function unhighlight(){cy.elements('.faded, .path').removeClass('faded path');}
  function highlight(n){
    cy.batch(function(){
      unhighlight();
      var p=pathOf([n],function(id){return cy.getElementById(id).visible();});
      n.connectedEdges(':visible').forEach(function(e){p.edges[e.id()]=true;p.nodes[e.source().id()]=true;p.nodes[e.target().id()]=true;});
      cy.nodes(':visible').forEach(function(m){if(!p.nodes[m.id()]) m.addClass('faded');});
      cy.edges(':visible').forEach(function(e){e.addClass(p.edges[e.id()]?'path':'faded');});
    });
  }

  // ── filter: namespaces and solomog bundles ──
  function terms(){return STATE.filter.toLowerCase().split(/[,\s]+/).filter(Boolean);}
  function matches(n){
    if(n.data('ghost')||n.data('isUnusedAnchor')) return false;
    var names=[n.data('ns'),n.data('bundle')].filter(function(x){return x&&x[0]!=='(';}).map(function(x){return x.toLowerCase();});
    return terms().some(function(t){return names.some(function(x){return x.indexOf(t)>=0;});});
  }
  function applyFilter(shown){
    var seeds=cy.nodes().filter(function(n){return shown[n.id()]&&matches(n);}).toArray();
    MATCHED=seeds.length;
    var keep=pathOf(seeds,function(id){return !!shown[id];}).nodes, hit={};
    seeds.forEach(function(n){hit[n.id()]=true;});
    cy.nodes('[?isUnusedAnchor]').forEach(function(a){
      if(shown[a.id()]&&a.outgoers('node').some(function(m){return keep[m.id()];})) keep[a.id()]=true;
    });
    Object.keys(keep).forEach(function(id){var n=cy.getElementById(id);if(!hit[id]&&!n.data('isUnusedAnchor')) n.addClass('context');});
    return keep;
  }
  var MATCHED=0;

  // ── groups: many nodes with the same connections become one ──
  // Nodes start alike when kind and status match, then split until every member of a class has the
  // same edges, labels included, to the same classes. A class under the minimum is drawn node by node, and so are the
  // nodes picked from a group's panel, which can split other classes, so that repeats.
  var GROUP_MIN=10, REP={}, APART={};
  function groupLookAlikes(shown){
    var ids=Object.keys(shown), adj={}, color={}, own={};
    if(ids.length<GROUP_MIN) return shown;
    ids.forEach(function(id){
      var n=cy.getElementById(id);
      adj[id]=[]; if(APART[id]||n.data('isUnusedAnchor')) own[id]=true;
    });
    var es=cy.edges().filter(function(e){return adj[e.source().id()]&&adj[e.target().id()];}).toArray();
    es.forEach(function(e){
      var s=e.source().id(), t=e.target().id(), r=e.data('rel');
      adj[s].push(['>'+r+':',t]); adj[t].push(['<'+r+':',s]);
    });
    // Which routes a ReferenceGrant allows isn't an edge, but it is a difference.
    ids.forEach(function(id){(cy.getElementById(id).data('uses')||[]).forEach(function(u){
      if(adj[u.from]){adj[id].push(['uses:',u.from]);adj[u.from].push(['used by:',id]);}
    });});
    function start(id){
      if(own[id]) return '='+id;
      var n=cy.getElementById(id), d=n.data();
      return [d.styleKey,d.role,d.status,!!d.ghost,!!d.orphan,!!d.root,d.loaded,sidesOf(n).join('+'),n.hasClass('context'),n.hasClass('bridge')].join('|');
    }
    function number(f){var seen={}, k=0, next={}; ids.forEach(function(id){var s=f(id); if(!(s in seen)) seen[s]=k++; next[id]=seen[s];}); color=next; return k;}
    for(var changed=true;changed;){
      var count=number(start), more=0;
      while((more=number(function(id){return color[id]+'#'+adj[id].map(function(a){return a[0]+color[a[1]];}).sort().join();}))>count) count=more;
      var size={}; ids.forEach(function(id){size[color[id]]=(size[color[id]]||0)+1;});
      changed=false;
      ids.forEach(function(id){if(!own[id]&&size[color[id]]<GROUP_MIN){own[id]=true;changed=true;}});
    }
    var groups={};
    ids.forEach(function(id){if(!own[id]) (groups[color[id]]=groups[color[id]]||[]).push(id);});
    var keys=Object.keys(groups); if(!keys.length) return shown;
    var out={}; ids.forEach(function(id){if(own[id]) out[id]=true;});
    keys.forEach(function(k,i){
      var m=groups[k].sort(), d=cy.getElementById(m[0]).data(), id='__group_'+i;
      m.forEach(function(x){REP[x]=id;}); out[id]=true;
      var nss={}; m.forEach(function(x){nss[cy.getElementById(x).data('ns')]=true;}); nss=Object.keys(nss);
      var g=cy.add({group:'nodes',data:{id:id,isGroup:true,members:m,label:d.kind+' ×'+m.length,name:m.length+' look-alikes',kind:d.kind,kindKey:d.kindKey,
        styleKey:d.styleKey,role:d.role,plane:d.plane,product:d.product,products:d.products,root:d.root,ghost:d.ghost,orphan:d.orphan,status:d.status,
        ns:nss.length>1?nss.length+' namespaces':nss[0]}});
      var uses=[]; m.forEach(function(x){uses=uses.concat(cy.getElementById(x).data('uses')||[]);});
      if(uses.length) g.data('uses',uses);
      ['orphan','context','bridge'].forEach(function(c){if(cy.getElementById(m[0]).hasClass(c)) g.addClass(c);});
    });
    var merged={};
    es.forEach(function(e){
      var s=REP[e.source().id()]||e.source().id(), t=REP[e.target().id()]||e.target().id();
      var times=String(e.data('rel')).match(/ ×(\d+)$/), r=times?e.data('rel').slice(0,-times[0].length):e.data('rel');
      if(s===t||(s===e.source().id()&&t===e.target().id())) return;
      var k='__ge_'+s+'>'+t+'>'+r;
      if(!merged[k]) merged[k]={id:k,source:s,target:t,text:r,relation:relOf(e),up:isUp(e),cross:e.data('cross'),refCount:0};
      merged[k].refCount+=times?Number(times[1]):1;
    });
    cy.add(Object.keys(merged).map(function(k){var d=merged[k]; d.rel=d.relation==='unused'?'unused':d.text+(d.refCount>1?' ×'+d.refCount:''); return {group:'edges',data:d};}));
    return out;
  }

  // ── after a layout: keep edges off nodes, and labels off each other ──
  function curveAt(a,b,bow,t){   // the quadratic curve Cytoscape draws for one control point at weight .5
    var dx=b.x-a.x, dy=b.y-a.y, l=Math.sqrt(dx*dx+dy*dy)||1;
    var cx=(a.x+b.x)/2-dy/l*bow, cy_=(a.y+b.y)/2+dx/l*bow, u=1-t;
    return {x:u*u*a.x+2*u*t*cx+t*t*b.x, y:u*u*a.y+2*u*t*cy_+t*t*b.y};
  }
  function Boxes(){   // rectangles in a grid, so a lookup doesn't scan the whole page
    var cells={}, S=120;
    function each(b,f){for(var i=Math.floor(b.x1/S);i<=Math.floor(b.x2/S);i++)for(var j=Math.floor(b.y1/S);j<=Math.floor(b.y2/S);j++)f(i+','+j);}
    this.add=function(b){each(b,function(k){(cells[k]=cells[k]||[]).push(b);});};
    this.cost=function(b,skip){
      var seen=[], c=0;
      each(b,function(k){(cells[k]||[]).forEach(function(o){
        if(seen.indexOf(o)<0&&!(skip&&skip[o.id])&&o.x1<b.x2&&o.x2>b.x1&&o.y1<b.y2&&o.y2>b.y1){seen.push(o);c+=o.cost;}
      });});
      return c;
    };
  }
  var CROWDED=0;
  function tidy(){
    var es=cy.edges(':visible').toArray(), nodes=new Boxes(), labels=new Boxes(), pairs={};
    CROWDED=0;
    if(es.length>3000) return;
    cy.batch(function(){
      cy.edges().removeClass('bow crowded');
      cy.nodes(':visible').forEach(function(n){
        var p=n.position(), w=n.width()/2+5, h=n.height()/2+5, lines=wrapped(n.data('label')).split('\n');
        var lw=Math.min(150,Math.max.apply(null,lines.map(function(l){return l.length;}))*5.6)/2;
        nodes.add({id:n.id(),x1:p.x-w,x2:p.x+w,y1:p.y-h,y2:p.y+h,cost:1});
        nodes.add({id:n.id(),x1:p.x-lw,x2:p.x+lw,y1:p.y+h,y2:p.y+h+12*lines.length,cost:.2});
      });
      es.forEach(function(e){var k=[e.source().id(),e.target().id()].sort().join('>');pairs[k]=(pairs[k]||0)+1;});
      es.forEach(function(e){
        var a=e.source().position(), b=e.target().position(), s=e.source().id(), t=e.target().id();
        var len=Math.sqrt((b.x-a.x)*(b.x-a.x)+(b.y-a.y)*(b.y-a.y)), skip={}, best=0;
        skip[s]=skip[t]=true;
        if(pairs[[s,t].sort().join('>')]===1&&s!==t){
          var up=b.x>=a.x?-1:1, low=Infinity, step=Math.min(60,30+len*.05), n=Math.min(60,Math.max(8,Math.ceil(len/12)));
          [0,1,-1,2,-2,3,-3,4,-4,5.5,-5.5,7,-7,9,-9].some(function(m){
            var bow=m*step*2*up, c=0;
            for(var i=1;i<n;i++){var p=curveAt(a,b,bow,i/n);c+=nodes.cost({x1:p.x-1,x2:p.x+1,y1:p.y-1,y2:p.y+1},skip);}
            if(c<low-.5||(m===0)){low=c;best=bow;}
            return low<1;   // a label underneath is acceptable, a node isn't
          });
        }
        e.scratch('bow',best); if(best) e.addClass('bow');
        var text=String(e.data('rel')||''), w=text.length*4.7/2+2, mid=curveAt(a,b,best,.5), spot=null;
        [.5,.6,.4,.7,.3,.78,.22].some(function(t){
          var p=curveAt(a,b,best,t), box={x1:p.x-w,x2:p.x+w,y1:p.y-6,y2:p.y+6,cost:1};
          if(labels.cost(box)||nodes.cost(box)) return false;
          labels.add(box); spot=p; return true;
        });
        e.scratch('lx',spot?spot.x-mid.x:0); e.scratch('ly',spot?spot.y-mid.y:0);
        if(!spot&&text&&e.data('rel')!=='unused'){e.addClass('crowded');CROWDED++;}
      });
    });
    cy.style().update();
  }

  // Hierarchical layout per product side, then the sides placed left→right. Per-side layout keeps
  // each product's tree readable; cross edges simply span the gap. In a single-product view the
  // bridge nodes join that side's layout so they sit next to what references them.
  function labelsCollide(nodes){
    if(nodes.length>600) return false;
    var b=nodes.map(function(n){
      var p=n.position(), lines=wrapped(n.data('label')).split('\n'), y=p.y+n.height()/2+4;
      var w=Math.max.apply(null,lines.map(function(l){return l.length;}))*5.2/2;
      return {x1:p.x-w,x2:p.x+w,y1:y,y2:y+11*lines.length};
    });
    return b.some(function(o,i){for(var j=i+1;j<b.length;j++) if(o.x1<b[j].x2&&o.x2>b[j].x1&&o.y1<b[j].y2&&o.y2>b[j].y1) return true; return false;});
  }
  function relayout(){
    var vis=cy.nodes(':visible');
    var groups, shared=null;
    if(MANY&&STATE.views.length!==1){
      var at={}, open=STATE.views.length?STATE.views:SIDE_IDS;
      vis.forEach(function(n){at[n.id()]=[side(n.data('product'))].concat(sidesOf(n)).filter(function(s){return open.indexOf(s)>=0;})[0]||'';});
      // A node whose only links lead to another side, such as a ReferenceGrant on a shared Service, sits there.
      vis.forEach(function(n){
        var near=n.neighborhood('node').filter(function(m){return at[m.id()];});
        if(near.length&&!n.data('root')&&!near.some(function(m){return at[m.id()]===at[n.id()];})) at[n.id()]=at[near[0].id()];
        if(!at[n.id()]) at[n.id()]=open[0];
      });
      groups=SIDE_IDS.map(function(s){return vis.filter(function(n){return at[n.id()]===s;});}).filter(function(g){return g.length;});
      // Two products: what both use goes under them, with whatever hangs only from that.
      if(groups.length===2){
        var mid={};
        vis.forEach(function(n){if(!n.data('root')&&sidesOf(n).filter(function(s){return open.indexOf(s)>=0;}).length>1) mid[n.id()]=true;});
        for(var grew=Object.keys(mid).length>0;grew;){
          grew=false;
          vis.forEach(function(n){
            if(mid[n.id()]||n.data('root')||n.data('isUnusedAnchor')) return;
            var near=n.neighborhood('node').filter(':visible');
            if(near.length&&!near.some(function(m){return !mid[m.id()];})){mid[n.id()]=true;grew=true;}
          });
        }
        shared=vis.filter(function(n){return mid[n.id()];});
        if(!shared.length||groups.some(function(g){return !g.difference(shared).length;})) shared=null;
        else groups=[groups[0].difference(shared),shared,groups[1].difference(shared)];
      }
    } else groups=[vis];
    var laid=[];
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
      if(nodes===shared) roots=nodes.filter(function(n){return sidesOf(n).length>1;});
      // Nodes with no line at all would take the top row. They go in a row of their own underneath.
      var alone=nodes.filter(function(n){return !roots.anySame(n)&&!n.connectedEdges(':visible').length;});
      if(alone.length===nodes.length) alone=cy.collection();
      function lay(room){
        eles.difference(alone).layout({name:'breadthfirst',directed:false,roots:roots.length?roots:undefined,
          spacingFactor:1.3,padding:30,avoidOverlap:true,nodeDimensionsIncludeLabels:room,animate:false}).run();
      }
      lay(false);
      if(labelsCollide(nodes.difference(alone))) lay(true);
      var tree=nodes.difference(alone).boundingBox();
      alone.forEach(function(n,i){n.position({x:tree.x1+60+(i%10)*150,y:tree.y2+70+Math.floor(i/10)*70});});
      laid.push({nodes:nodes,bb:nodes.boundingBox()});
    });
    // Sides go left to right. Three or more can wrap, into the number of columns that zooms in furthest.
    var GAP=220, cols=laid.length, best=0;
    function place(c,move){
      var x=0, y=0, w=0, rowH=0;
      laid.forEach(function(s,i){
        if(i&&i%c===0){x=0;y+=rowH+GAP;rowH=0;}
        if(move) s.nodes.shift({x:x-s.bb.x1,y:y-s.bb.y1});
        x+=s.bb.w+GAP; w=Math.max(w,x-GAP); rowH=Math.max(rowH,s.bb.h);
      });
      return Math.min(cy.width()/w,cy.height()/(y+rowH));
    }
    if(laid.length>2) for(var c=laid.length;c>0;c--){var z=place(c);if(z>best*1.15){best=z;cols=c;}}
    if(shared&&laid.length===3&&laid[1].nodes===shared){
      // Under both trees, centered, so the lines from each side run down and inward.
      var mine=laid.splice(1,1)[0]; GAP=90; place(2,true);
      var l=laid[0].nodes.boundingBox(), r=laid[1].nodes.boundingBox();
      shared.shift({x:(l.x1+r.x2)/2-(mine.bb.x1+mine.bb.x2)/2,y:Math.max(l.y2,r.y2)+70-mine.bb.y1});
    } else if(laid.length) place(cols,true);
    tidy(); renderLegend();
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

  function esc(s){return String(s).replace(/[&<>"]/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c];});}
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
  function render(n){
    var d=n.data(), det=d.detail||{}, s=d.status||'na';
    var prod=d.product?esc((d.products||[d.product]).join(' + '))+' · ':'';
    var h='<div class="k">'+prod+esc(d.kind)+'</div><div class="name">'+esc(d.name)+'</div>';
    h+='<span class="badge '+s+'">'+(s==='ok'?'✓ active':s==='bad'?'✗ inactive':s==='warn'?'⚠ warning':'—')+'</span>';
    var ld=loadedLabel(d.loaded);
    if(ld) h+='<span class="badge '+ld.cls+'">'+ld.text+'</span>';
    if(d.orphan) h+='<div class="hint" style="color:#ffb454;margin-top:6px">⚠ unused — '
      +(MODELS[d.product]?esc(MODELS[d.product].unusedNote||'no root of this product reaches it (applied, but not wired in)')
        :KSIDE[d.product]?'no Agent references this (applied, but nothing uses it)':'not reachable from any Gateway (applied, but not wired in)')+'</div>';
    if(d.ghost||d.missing) h+='<div class="hint" style="margin-top:6px">'+(D.fileMode?'Referenced, but not in this input.':'Referenced, but not in the cluster.')+'</div>';
    if(n.hasClass('bridge')) h+='<div class="hint" style="margin-top:6px">shown from the '+esc(side(d.product))+' side because a cross-product edge reaches it — switch to “all” for its full context</div>';
    if(d.loaded==='false' && s==='ok')
      h+='<div class="hint" style="color:#ffb454;margin-top:6px">⚠ CR status is active but this resource is not in the proxy /config_dump</div>';
    if(d.isGroup){
      document.getElementById('detail').innerHTML=h+'<div class="hint" style="margin-top:6px">'+d.members.length+' '+esc(d.kind)
        +' objects with the same status and the same connections. Other fields, such as hostnames, can differ. Click one to draw it by itself, with its own path.</div>'
        +'<table>'+row('namespace',esc(d.ns))+'</table><button id="ungroup">Show all '+d.members.length+'</button><div class="members">'
        +d.members.map(function(id){var m=cy.getElementById(id).data();return '<a href="#'+encodeURIComponent(id)+'">'+esc((m.ns&&m.ns[0]!=='('?m.ns+'/':'')+m.name)+'</a>';}).join('')+'</div>';
      // The hash stays the same when a member is picked twice, so hashchange can't be the only trigger.
      Array.prototype.forEach.call(document.querySelectorAll('.members a'),function(a){
        a.onclick=function(){if(a.hash===location.hash) pickFromHash();};
      });
      document.getElementById('ungroup').onclick=function(){d.members.forEach(function(id){APART[id]=true;});applyVisibility();relayout();};
      CUR=null; return;
    }
    h+='<table>'+row('namespace',esc(d.ns||'-'));
    if(d.bundle) h+=row('bundle',esc(d.bundle));
    if(d.loaded && d.loaded!=='na')
      h+=row('loaded in proxy', d.loaded==='true'?'yes':'no');
    Object.keys(det).forEach(function(k){
      var v=det[k]; if(v==null) return;
      if(Array.isArray(v)) v=v.length?v.map(esc).join('<br>'):'—';
      else v=esc(v===''?'—':v);
      h+=row(k,v);
    });
    // Policies for a whole namespace have no line to what they cover, and their product may be hidden.
    var wide=cy.nodes('[role="policy"]').filter(function(p){return governed(p).indexOf(n)>=0;});
    if(wide.length) h+=row('also covered by',wide.map(function(p){
      var s=side(p.data('product')), what=String(p.data('label')).split('\n')[1];
      return esc((MODELS[s]?MODELS[s].label+': ':'')+p.data('kind')+' '+p.data('name')+(what?' ('+what+')':''))
        +(p.visible()?'':'<div class="hint" style="margin-top:0">hidden in this view</div>');
    }).join('<br>')+'<div class="hint" style="margin-top:0">applies to pods in the mesh</div>');
    // who points at this node (excluding structural control-plane edges)
    var refs=n.incomers('edge').filter(function(e){return !STRUCTURAL[e.data('rel')];});
    if(refs.length&&(d.kind!=='Gateway'||MODELS[d.product])){
      var total=0, by=[];
      refs.forEach(function(e){
        total+=Number(e.data('refCount')||1);
        by.push(who(e.source())+' — '+esc(e.data('rel')));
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
  cy.on('tap','node',function(e){ if(e.target.data('isUnusedAnchor'))return; render(e.target); highlight(e.target); });
  cy.on('dragfree','node',tidy);
  var EMPTY='<div class="empty">Click a node to inspect it'+((SIDES.agentgateway&&!D.fileMode)?', or open the dump panel.':'.')+'</div>';
  document.getElementById('detail').innerHTML=EMPTY;
  cy.on('tap',function(e){if(e.target===cy){unhighlight();document.getElementById('detail').innerHTML=EMPTY;}});
  document.getElementById('show-dump').addEventListener('click',function(){cy.nodes().unselect();unhighlight();renderDump();});

  // legend — only the kinds in the current view, each with its canvas SHAPE + fill colour; then
  // the plane grouping the colours encode; then status as a ring (status is the node BORDER).
  var ORDER=Object.keys(KINDS);
  function sw(shape,color){return '<i class="'+shape+'" style="background:'+color+'"></i>';}
  function ring(color){return '<i class="ring" style="border-color:'+color+'"></i>';}
  function fitLegend(){document.getElementById('legend').style.maxWidth=(cy.container().clientWidth-24)+'px';}
  window.addEventListener('resize',fitLegend);
  function renderLegend(){
    var present={}, hasCross=false, hasMissing=false, hasWarn=false, groups=0;
    cy.nodes(':visible').forEach(function(n){
      if(n.data('isUnusedAnchor')) return;
      present[n.data('styleKey')]=true;
      if(n.data('missing')||n.data('ghost')) hasMissing=true;
      if(n.data('status')==='warn') hasWarn=true;
      if(n.data('isGroup')) groups++;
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
      +(hasWarn?'<span>'+ring('#ffe45c')+'warning</span>':'')
      +'<span><i class="ring dash" style="border-color:#ffb454"></i>unused</span>'
      +(hasMissing?'<span><i class="ring dash" style="border-color:#9fb0d0"></i>'+(D.fileMode?'not in this input':'not in the cluster')+'</span>':'')
      +'<br><b style="color:#8a97b0">edges:</b> ×N + thicker line = repeated use'
      +(hasCross?' · <span style="color:#ff9e64">- - cross-product traffic</span>':'')
      +(CROWDED?' · '+CROWDED+' label(s) hidden for space: click a node to see its own':'')
      +(groups?'<br><b style="color:#8a97b0">groups:</b> a double border is many look-alikes; click it to list them':'')
      +(terms().length?'<br><b style="color:#8a97b0">filter:</b> '+(MATCHED?MATCHED+' match; dimmed nodes are on their path':'<span style="color:#ff8098">nothing in this view matches'+(cy.nodes().some(function(n){return matches(n)&&!n.data('isGroup');})?'. Try the “all” view, or the unused and control-plane boxes':'')+'</span>'):'');
    document.getElementById('legend').innerHTML=h;
    fitLegend();
  }

  // view switch — only when both sides have something to show
  function readViews(v){   // "gloo-edge,kgateway" → the sides that are here, none meaning all
    var ids=String(v||'').split(',').filter(function(id){return SIDES[id];});
    return ids.length===Object.keys(SIDES).length?[]:ids;
  }
  function paintViews(){
    Array.prototype.forEach.call(document.querySelectorAll('#views button'),function(b){
      var id=b.getAttribute('data-view');
      b.className=(id==='all'?!STATE.views.length:STATE.views.indexOf(id)>=0)?'on':'';
    });
  }
  function setView(v){STATE.views=readViews(v);paintViews();applyVisibility();relayout();}
  // From "all", a click narrows to that product. After that, clicks add and remove products.
  function toggleView(id){
    if(id==='all') return setView('');
    var on=STATE.views.indexOf(id)>=0;
    setView((on?STATE.views.filter(function(x){return x!==id;}):STATE.views.concat(id)).join(','));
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
      return '<button data-view="'+v.id+'"'+(v.id==='all'?'':' title="click to add or remove"')+'>'+esc(v.label)+'</button>';
    }).join('');
    Array.prototype.forEach.call(document.querySelectorAll('#views button'),function(b){
      b.addEventListener('click',function(){toggleView(b.getAttribute('data-view'));});
    });
    STATE.views=readViews(D.view); paintViews();
  } else document.getElementById('views').style.display='none';
  if(!SIDES.agentgateway || D.fileMode) document.getElementById('show-dump').style.display='none';

  // A file render with no Gateway would hide every route behind the unused toggle.
  if(D.fileMode){
    var realGw=0;
    cy.nodes('[kind="Gateway"], [?root]').forEach(function(n){ if(!n.data('ghost')) realGw++; });
    if(!realGw){ STATE.unused=true; document.getElementById('unused').checked=true; }
  }

  // FILTER= can name config that starts hidden. Show it rather than an empty page.
  function showHiddenMatches(){
    var hits=cy.nodes().filter(matches);
    if(!terms().length||!hits.length||hits.some(passesToggles)) return;
    if(hits.some(function(n){return n.data('orphan');})){STATE.unused=true;document.getElementById('unused').checked=true;}
    if(!hits.some(passesToggles)){STATE.aux=true;document.getElementById('aux').checked=true;}
  }

  // controls
  document.getElementById('unused').addEventListener('change',function(e){STATE.unused=e.target.checked;applyVisibility();relayout();});
  document.getElementById('aux').addEventListener('change',function(e){STATE.aux=e.target.checked;applyVisibility();relayout();});
  document.getElementById('collapse').addEventListener('change',function(e){STATE.collapse=e.target.checked;APART={};applyVisibility();relayout();});
  var FI=document.getElementById('filter'), ftimer=null;
  function setFilter(v){
    clearTimeout(ftimer); FI.value=v; if(v===STATE.filter) return;
    STATE.filter=v; applyVisibility(); relayout();
  }
  (function(){
    var names={};
    cy.nodes().forEach(function(n){
      if(n.data('ghost')||n.data('isUnusedAnchor')) return;
      if(n.data('ns')&&n.data('ns')[0]!=='(') names[n.data('ns')]=names[n.data('ns')]||'namespace';
      if(n.data('bundle')) names[n.data('bundle')]='bundle';
    });
    document.getElementById('filter-names').innerHTML=Object.keys(names).sort().map(function(x){return '<option value="'+esc(x)+'">'+names[x]+'</option>';}).join('');
  })();
  FI.value=STATE.filter;
  FI.addEventListener('input',function(){clearTimeout(ftimer);ftimer=setTimeout(function(){setFilter(FI.value);},350);});
  FI.addEventListener('change',function(){setFilter(FI.value);});
  document.getElementById('filter-clear').addEventListener('click',function(){setFilter('');});
  document.getElementById('relayout').addEventListener('click',relayout);
  markOrphans();      // flag + cluster config nothing uses
  showHiddenMatches();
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
      if(!inView(n)){setView(STATE.views.concat(sidesOf(n)[0]).join(','));changed=false;}
      if(changed) applyVisibility();
      if(terms().length&&!n.visible()&&!REP[id]){STATE.filter='';FI.value='';applyVisibility();changed=true;}
      if(REP[id]){APART[id]=true;applyVisibility();changed=true;}
      if(changed) relayout();
      cy.nodes().unselect(); render(n); n.select(); highlight(n);
    }
  }
  window.addEventListener('hashchange',pickFromHash); pickFromHash();
  // resizable side panel — drag the grip; cy re-fits its canvas to the new width
  var grip=document.getElementById('grip'), sidep=document.getElementById('side'), dragging=false;
  grip.addEventListener('mousedown',function(e){dragging=true;grip.classList.add('drag');document.body.style.userSelect='none';e.preventDefault();});
  window.addEventListener('mousemove',function(e){
    if(!dragging)return;
    var w=Math.max(300,Math.min(window.innerWidth-e.clientX-3, window.innerWidth*0.88));
    sidep.style.flexBasis=w+'px'; cy.resize(); fitLegend();
  });
  window.addEventListener('mouseup',function(){if(dragging){dragging=false;grip.classList.remove('drag');document.body.style.userSelect='';cy.resize();}});
})();
