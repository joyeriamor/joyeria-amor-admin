(() => {
  "use strict";
  const KEY = "joyeria-amor-admin:appearance:v1";
  const palettes = [
    { id: "rose", name: "Rosa Amor", accent: "#bc1464", tint: "#fce7f1", deep: "#702c55" },
    { id: "emerald", name: "Esmeralda", accent: "#147a58", tint: "#def3e9", deep: "#245b46" },
    { id: "navy", name: "Azul noche", accent: "#2956b2", tint: "#e4ebff", deep: "#253f79" },
    { id: "violet", name: "Amatista", accent: "#7547a4", tint: "#f0e6fb", deep: "#513a75" }
  ];
  const modes = [{id:"light",name:"Claro",icon:"☀"},{id:"dark",name:"Oscuro",icon:"☾"},{id:"system",name:"Automático",icon:"◐"}];
  const defaults = {palette:"rose", mode:"light"};
  const media = typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;
  const normalize = val => {
    val = val && typeof val === "object" ? val : {};
    return {
      palette: palettes.some(p=>p.id===val.palette) ? val.palette : defaults.palette,
      mode: modes.some(m=>m.id===val.mode) ? val.mode : defaults.mode
    };
  };
  let state = {...defaults};
  try { state = normalize(JSON.parse(localStorage.getItem(KEY))); } catch {}
  const resolvedMode = () => state.mode === "system" ? (media && media.matches ? "dark" : "light") : state.mode;
  function apply(){
    const root = document.documentElement;
    const dark=resolvedMode()==="dark";
    root.dataset.palette=state.palette;
    root.dataset.mode=dark?"dark":"light";
    root.style.colorScheme=dark?"dark":"light";
    const browserTheme=document.querySelector('meta[name="theme-color"]');
    if(browserTheme) browserTheme.setAttribute("content",dark?"#1b1a23":palettes.find(p=>p.id===state.palette).accent);
    document.querySelectorAll("[data-theme-toggle]").forEach(btn=>{
      const label=dark?"Activar modo claro":"Activar modo oscuro";
      btn.setAttribute("aria-label",label);
      btn.title=label;
      btn.querySelector("[data-theme-icon]").textContent=dark?"☀":"☾";
      const caption=btn.querySelector("[data-theme-label]");
      if(caption) caption.textContent=dark?"Modo claro":"Modo oscuro";
    });
    document.querySelectorAll("#themeHost input[data-theme-setting]").forEach(input=>{
      input.checked=state[input.dataset.themeSetting]===input.value;
    });
  }
  function update(patch){
    state = normalize({...state,...patch});
    try { localStorage.setItem(KEY,JSON.stringify(state)); } catch {}
    apply();
  }
  function init(){
    document.querySelectorAll("[data-theme-toggle]").forEach(btn=>btn.addEventListener("click",()=>update({mode:resolvedMode()==="dark"?"light":"dark"})));
    apply();
  }
  function mount(host){
    if(!host) return;
    host.innerHTML = '<div class="panel-header appearance-header"><div><h2>Apariencia</h2><p class="muted">Personaliza los colores y el modo de visualización.</p></div><button class="secondary" id="themeReset" type="button">Restablecer</button></div>'+
      '<div class="panel-body appearance-body"><fieldset class="theme-fieldset"><legend>Tema de color</legend><div class="theme-palette-grid">'+
      palettes.map(p=>'<label class="theme-palette"><input type="radio" name="theme_palette" data-theme-setting="palette" value="'+p.id+'"><span class="theme-sample" style="--sample-accent:'+p.accent+';--sample-tint:'+p.tint+';--sample-deep:'+p.deep+'"><span class="sample-side"></span><span class="sample-screen"><span class="sample-banner"></span><span class="sample-cards"><i></i><i></i><i></i></span></span></span><span class="theme-sample-label">'+p.name+'<span class="theme-selected" aria-hidden="true">✓</span></span></label>').join("")+
      '</div></fieldset><fieldset class="theme-fieldset"><legend>Modo de pantalla</legend><div class="theme-mode-grid">'+
      modes.map(m=>'<label class="theme-mode"><input type="radio" name="theme_mode" data-theme-setting="mode" value="'+m.id+'"><span class="theme-mode-content"><span class="theme-mode-icon" aria-hidden="true">'+m.icon+'</span>'+m.name+'</span></label>').join("")+
      '</div></fieldset><p class="appearance-note"><span aria-hidden="true">✓</span> Los cambios se guardan automáticamente en este navegador.</p></div>';
    host.querySelectorAll("input[data-theme-setting]").forEach(input=>input.addEventListener("change",()=>{if(input.checked) update({[input.dataset.themeSetting]:input.value})}));
    host.querySelector("#themeReset").addEventListener("click",()=>update(defaults));
    apply();
  }
  if(media?.addEventListener) media.addEventListener("change",()=>{if(state.mode==="system")apply()});
  else if(media?.addListener) media.addListener(()=>{if(state.mode==="system")apply()});
  window.addEventListener("storage",e=>{
    if(e.key===KEY||e.key===null){
      try{state=normalize(JSON.parse(localStorage.getItem(KEY)))}catch{state={...defaults}}
      apply();
    }
  });
  window.JATheme = Object.freeze({mount, get:()=>({...state}), set:update});
  apply();
  if(document.readyState==="loading") document.addEventListener("DOMContentLoaded",init,{once:true});
  else init();
})();
