"""Add a script to a rendered graph that writes what the page drew into <pre id="state">."""
import os, sys
t = open(sys.argv[1]).read()
hook = "  window.addEventListener('hashchange',pickFromHash);"
assert t.count(hook) == 1, "page.js hook not found"
t = t.replace(hook, r"""
  (function(){
    var out={error:null};
    try{
      if(%s){document.getElementById('unused').click();}
      if('%s') setView('%s');
      %s
      if('%s') setFilter('%s');
      if('%s'){location.hash='#'+encodeURIComponent('%s');pickFromHash();}
      out.detail=document.getElementById('detail').innerText;
      out.views=document.getElementById('views').innerText; out.legend=document.getElementById('legend').innerText;
      out.nodes=cy.nodes(':visible').map(function(n){var p=n.position();return {id:n.id(),x:Math.round(p.x),y:Math.round(p.y),
        shape:n.style('shape'),color:n.style('background-color'),w:n.style('width'),h:n.style('height'),border:n.style('border-color'),label:n.data('label'),members:(n.data('members')||[]).length,classes:n.classes().join(' ')};});
      out.unused=cy.nodes('.orphan').map(function(n){return n.id();}).sort();
      out.edges=cy.edges(':visible').length;
      out.path=cy.nodes(':visible').not('.faded').map(function(n){return n.id();}).sort();
      out.pathEdges=cy.edges('.path').map(function(e){return e.source().id()+' > '+e.target().id()+' '+relOf(e);}).sort();
      out.bowed=cy.edges('.bow').filter(':visible').map(function(e){return e.source().id()+' > '+e.target().id();});
      out.crowded=CROWDED; out.labelsCollide=labelsCollide(cy.nodes(':visible')); out.on=Array.prototype.map.call(document.querySelectorAll('#views .on'),function(b){return b.innerText;}).join(' ');
      // edges whose drawn curve crosses a node that isn't one of their ends
      out.through=cy.edges(':visible').filter(function(e){
        var a=e.source().position(), b=e.target().position(), hit=false;
        for(var i=1;i<100&&!hit;i++){var p=curveAt(a,b,e.scratch('bow')||0,i/100);
          hit=cy.nodes(':visible').some(function(n){var q=n.position();return n.id()!==e.source().id()&&n.id()!==e.target().id()&&Math.abs(q.x-p.x)<n.width()/2&&Math.abs(q.y-p.y)<n.height()/2;});}
        return hit;}).length;
    }catch(e){out.error=String(e);}
    var p=document.createElement('pre');p.id='state';p.textContent=JSON.stringify(out);document.body.appendChild(p);
  })();
""" % ("true" if os.environ.get("UNUSED") == "true" else "false", *[os.environ.get("VIEW", "")] * 2, os.environ.get("RUN_JS", ""), *[os.environ.get(k, "") for k in ("FILTER_TEXT", "PICK") for _ in (0, 1)]) + hook)
sys.stdout.write(t)
