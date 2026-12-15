// Aplica o tema guardado (escuro por defeito) antes de a pagina desenhar.
(function(){
  var t = 'dark';
  try { var s = localStorage.getItem('theme'); if (s === 'light' || s === 'dark') t = s; } catch (e) {}
  document.documentElement.setAttribute('data-theme', t);
  window.setTheme = function(v){ document.documentElement.setAttribute('data-theme', v); try { localStorage.setItem('theme', v); } catch (e) {} };
})();
