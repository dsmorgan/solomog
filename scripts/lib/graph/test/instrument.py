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
      out.views=document.getElementById('views').innerText; out.legend=document.getElementById('legend').innerText;
      out.nodes=cy.nodes(':visible').map(function(n){var p=n.position();return {id:n.id(),x:Math.round(p.x),y:Math.round(p.y),
        shape:n.style('shape'),color:n.style('background-color'),w:n.style('width'),h:n.style('height'),border:n.style('border-color'),classes:n.classes().join(' ')};});
      out.unused=cy.nodes('.orphan').map(function(n){return n.id();}).sort();
      out.edges=cy.edges(':visible').length;
    }catch(e){out.error=String(e);}
    var p=document.createElement('pre');p.id='state';p.textContent=JSON.stringify(out);document.body.appendChild(p);
  })();
""" % ("true" if os.environ.get("UNUSED") == "true" else "false", os.environ.get("VIEW", ""), os.environ.get("VIEW", "")) + hook)
sys.stdout.write(t)
