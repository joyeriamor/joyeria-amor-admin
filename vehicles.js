"use strict";
window.JA_VEHICLES=(()=>{
 const kinds={verification_1:"Verificación · 1.er semestre",verification_2:"Verificación · 2.º semestre",tenencia:"Tenencia / derechos vehiculares"};
 const unitStates={operational:"Activo",maintenance:"En mantenimiento",inactive:"Inactivo"};
 const complianceStates={pending:"Pendiente",completed:"Realizado",not_applicable:"No aplica"};
 const categories={preventive:"Mantenimiento preventivo",corrective:"Reparación / correctivo",oil:"Aceite y filtros",tires:"Llantas y alineación",brakes:"Frenos",battery:"Batería",general:"Servicio general",other:"Otro"};
 const serviceStates={scheduled:"Programado",completed:"Realizado"};
 function create({$,esc,money,date,today,year,rpc,can,header,button,setView,empty,pill,dialog,reasonField,toast,errMsg,refresh,isCurrent}){
  let selectedYear=year(),tab="registry",search="",advisorFilter="all",vehicleFilter="all",data=null,modalRequest=0;
  const idEq=(a,b)=>String(a)===String(b),vehicle=id=>data?.vehicles.find(v=>idEq(v.id,id));
  const compliance=(id,k)=>data.compliance.find(c=>idEq(c.vehicle_id,id)&&c.kind===k);
  const fmtKm=n=>n==null?"—":Number(n).toLocaleString("es-MX")+" km";
  const fmtAmount=n=>n==null?"—":money(n);
  const advisorName=v=>v.advisor_name||"Sin asignar";
  const control=(label,name,value="",type="text",attrs="",full=false)=>'<div class="field'+(full?' full':'')+'"><label for="veh_'+name+'">'+esc(label)+'</label><input id="veh_'+name+'" name="'+name+'" type="'+type+'" value="'+esc(value??"")+'" '+attrs+'></div>';
  const select=(label,name,values,value,full=false,required=true)=>'<div class="field'+(full?' full':'')+'"><label for="veh_'+name+'">'+esc(label)+'</label><select id="veh_'+name+'" name="'+name+'" '+(required?'required':'')+'>'+values.map(([val,text])=>'<option value="'+esc(val)+'" '+(idEq(val,value??"")?'selected':'')+'>'+esc(text)+'</option>').join("")+'</select></div>';
  const notes=(value)=>'<div class="field full"><label for="veh_notes">Observaciones</label><textarea id="veh_notes" name="notes" maxlength="2000">'+esc(value??"")+'</textarea></div>';
  const detail=(pairs)=>'<div class="detail-grid vehicle-details">'+pairs.map(([label,val])=>'<div class="detail-cell"><small>'+esc(label)+'</small><strong>'+esc(val??"—")+'</strong></div>').join("")+'</div>';
  const statusPill=(v)=>pill(unitStates[v.status]||v.status,v.status==="operational"?"ok":v.status==="maintenance"?"warn":"");
  function compLabel(c){if(!c)return "Sin registro";if(c.status==="pending"&&c.due_on&&c.due_on<today())return "Vencido";return complianceStates[c.status]}
  const compPill=c=>pill(compLabel(c),c?.status==="completed"?"ok":c?.status==="not_applicable"?"":compLabel(c)==="Vencido"?"danger":"warn");
  function nextDue(u,v){
   const dt=u.due_on,km=u.due_km,limit=new Date(today()+"T00:00:00Z");limit.setUTCDate(limit.getUTCDate()+30);const horizon=limit.toISOString().slice(0,10);
   if((dt&&dt<today())||(km!=null&&v?.odometer!=null&&Number(v.odometer)>=Number(km)))return "due";
   if(dt&&dt<=horizon||km!=null&&v?.odometer!=null&&Number(km)-Number(v.odometer)<=500)return "soon";
   return "later";
  }
  const nextText=u=>[u.due_on?date(u.due_on):"",u.due_km!=null?fmtKm(u.due_km):""].filter(Boolean).join(" · ")||"—";
  const alertPill=(u,v)=>{const s=nextDue(u,v);return pill(s==="due"?"Por atender":s==="soon"?"Próximo":"Programado",s==="due"?"danger":s==="soon"?"warn":"")};
  const filteredVehicles=()=>data.vehicles.filter(v=>{
   const text=[v.model,v.plate,v.vin,v.model_year,v.advisor_name].join(" ").toLocaleLowerCase("es-MX");
   return (!search||text.includes(search.toLocaleLowerCase("es-MX")))&&(advisorFilter==="all"||advisorFilter==="none"&&!v.advisor_id||idEq(advisorFilter,v.advisor_id));
  });
  const filteredServices=()=>data.services.filter(s=>vehicleFilter==="all"||idEq(s.vehicle_id,vehicleFilter)).filter(s=>{const v=vehicle(s.vehicle_id);return !search||[v?.model,v?.plate,s.description,s.provider,categories[s.category]].join(" ").toLocaleLowerCase("es-MX").includes(search.toLocaleLowerCase("es-MX"))});
  function stat(label,value,foot){return '<article class="vehicle-stat"><small>'+esc(label)+'</small><strong>'+esc(value)+'</strong><span>'+esc(foot)+'</span></article>'}
  function yearSelector(){return '<form id="vehicleYearForm" class="vehicle-year"><label for="vehicleYear">Ejercicio</label><input id="vehicleYear" name="year" type="number" min="1900" max="2100" step="1" required value="'+selectedYear+'"><button class="secondary" type="submit">Consultar</button></form>'}
  function table(headers,rows,blank){return rows.length?'<div class="table-wrap"><table class="data-table vehicle-table"><thead><tr>'+headers.map(h=>'<th>'+esc(h)+'</th>').join("")+'</tr></thead><tbody>'+rows.map(row=>'<tr>'+row.map(c=>'<td>'+c+'</td>').join("")+'</tr>').join("")+'</tbody></table></div>':empty(blank)}
  const compBtn=(v,k)=>{const c=compliance(v.id,k);return '<button type="button" class="vehicle-compliance-button" data-vehicle-compliance="'+v.id+':'+k+'" aria-label="'+esc(kinds[k]+" "+v.plate+' · '+compLabel(c))+'">'+compPill(c)+(c?.completed_on?'<small>'+date(c.completed_on)+'</small>':c?.due_on?'<small>Vence '+date(c.due_on)+'</small>':'')+'</button>'};
  function registryRows(rows){return table(["Automóvil","Placa","Núm. de serie (VIN)","Año","Verif. 1.er sem.","Verif. 2.º sem.","Tenencia","Asesor responsable","Kilometraje","Estado","Acciones"],rows.map(v=>[
   '<strong class="td-main">'+esc(v.model)+'</strong>','<span class="vehicle-plate">'+esc(v.plate)+'</span>','<span class="vehicle-vin">'+esc(v.vin)+'</span>',esc(v.model_year),
   compBtn(v,"verification_1"),compBtn(v,"verification_2"),compBtn(v,"tenencia"),'<span class="vehicle-owner">'+esc(advisorName(v))+'</span>'+(v.advisor_id&&!v.advisor_active?'<small class="td-sub">Responsable ya no activo</small>':''),esc(fmtKm(v.odometer)),statusPill(v),'<div class="row-actions"><button class="secondary" data-vehicle-open="'+v.id+'">Ver ficha</button>'+(can("vehicles","edit")?'<button class="subtle" data-vehicle-edit="'+v.id+'">Modificar</button>':'')+'</div>'
  ]),"No hay vehículos que coincidan con la búsqueda.");}
  function serviceRows(rows){return table(["Automóvil / placa","Fecha","Tipo / descripción","Estado","Kilómetros","Taller","Importe","Próximo servicio","Acciones"],rows.map(s=>{const v=vehicle(s.vehicle_id);return[
   '<strong class="td-main">'+esc(v?.model||"")+'</strong><span class="td-sub">'+esc(v?.plate||"")+'</span>',esc(date(s.service_on)),'<strong class="td-main">'+esc(categories[s.category]||"")+'</strong><span class="vehicle-wrap td-sub">'+esc(s.description)+'</span>',pill(serviceStates[s.status],s.status==="completed"?"ok":"warn"),esc(fmtKm(s.odometer)),esc(s.provider||"—"),esc(fmtAmount(s.amount)),esc([s.next_on?date(s.next_on):"",s.next_km!=null?fmtKm(s.next_km):""].filter(Boolean).join(" · ")||"—"),'<div class="row-actions"><button class="secondary" data-vehicle-service-view="'+s.id+'">Detalle</button>'+(can("vehicles","edit")?'<button class="subtle" data-vehicle-service-edit="'+s.id+'">Modificar</button>':'')+'</div>'
  ]}),"Todavía no hay servicios en el ejercicio seleccionado.");}
  function upcomingRows(){const rows=data.upcoming.filter(u=>vehicleFilter==="all"||idEq(u.vehicle_id,vehicleFilter)).sort((a,b)=>({due:0,soon:1,later:2}[nextDue(a,vehicle(a.vehicle_id))]-({due:0,soon:1,later:2}[nextDue(b,vehicle(b.vehicle_id))])));
   return table(["Automóvil / placa","Tipo","Fecha / kilometraje","Origen","Estado","Acción"],rows.map(u=>{const v=vehicle(u.vehicle_id);return['<strong class="td-main">'+esc(v?.model||"")+'</strong><span class="td-sub">'+esc(v?.plate||"")+'</span>',esc(categories[u.category]),esc(nextText(u)),esc(u.source==="scheduled"?"Servicio programado":"Próximo recomendado"),alertPill(u,v),'<button class="secondary" data-vehicle-open="'+u.vehicle_id+'">Ver ficha</button>']}),"No hay próximos servicios programados. Registra una fecha o kilometraje de próximo servicio para recibir avisos.");}
  function paint(){
   if(!data)return;
   const assigned=data.vehicles.filter(v=>v.advisor_id&&v.advisor_active).length,verified=data.vehicles.reduce((n,v)=>n+["verification_1","verification_2"].filter(k=>["completed","not_applicable"].includes(compliance(v.id,k)?.status)).length,0);
   const paid=data.vehicles.filter(v=>["completed","not_applicable"].includes(compliance(v.id,"tenencia")?.status)).length;
   const spend=data.services.filter(s=>s.status==="completed").reduce((sum,s)=>sum+Number(s.amount||0),0);
   const alerts=data.upcoming.filter(u=>nextDue(u,vehicle(u.vehicle_id))!=="later").length;
   const actions=(can("vehicles","edit")?button("+ Nuevo vehículo","vehicleAdd")+button("+ Registrar servicio","vehicleServiceAdd","secondary"):"")+button("Exportar CSV","vehicleExport","secondary");
   const tabs='<div class="vehicle-tabs" aria-label="Secciones de vehículos">'+[["registry","Padrón"],["services","Servicios y mantenimientos"],["upcoming","Próximos servicios"]].map(([k,t])=>'<button type="button" class="'+(tab===k?"primary":"secondary")+'" data-vehicle-tab="'+k+'" aria-pressed="'+(tab===k)+'">'+esc(t)+'</button>').join("")+'</div>';
   const filters=tab==="registry"?'<select id="vehicleAdvisorFilter" aria-label="Filtrar asesor"><option value="all">Todos los asesores</option><option value="none" '+(advisorFilter==="none"?"selected":"")+'>Sin asignar</option>'+data.advisors.map(a=>'<option value="'+a.id+'" '+(idEq(advisorFilter,a.id)?"selected":"")+'>'+esc(a.name)+'</option>').join("")+'</select>':'<select id="vehicleUnitFilter" aria-label="Filtrar vehículo"><option value="all">Todos los vehículos</option>'+data.vehicles.map(v=>'<option value="'+v.id+'" '+(idEq(vehicleFilter,v.id)?"selected":"")+'>'+esc(v.model+" · "+v.plate)+'</option>').join("")+'</select>';
   const rows=tab==="registry"?filteredVehicles():filteredServices();
   setView(header("Vehículos","Padrón, trámites anuales, responsables y servicios de la flotilla.",actions)+
    '<div class="vehicle-stats">'+stat("Vehículos",data.vehicles.length,assigned+" con responsable · "+(data.vehicles.length-assigned)+" sin responsable activo")+stat("Verificaciones",verified+" / "+(data.vehicles.length*2),"Semestres resueltos · "+selectedYear)+stat("Tenencia",paid+" / "+data.vehicles.length,"Trámites resueltos · "+selectedYear)+stat("Gasto en servicios",money(spend),alerts+" servicios próximos o por atender")+'</div>'+
    '<section class="panel vehicle-panel"><div class="vehicle-toolbar">'+tabs+yearSelector()+'</div><div class="toolbar vehicle-filters">'+(tab==="upcoming"?'':'<form id="vehicleSearchForm" class="search-form"><input type="search" id="vehicleSearch" aria-label="Buscar vehículo o servicio" placeholder="'+(tab==="registry"?"Placa, serie, automóvil o asesor":"Placa, descripción o taller")+'" value="'+esc(search)+'"><button class="secondary" type="submit">Buscar</button></form>')+filters+'<span class="small-text">'+(tab==="upcoming"?data.upcoming.length:rows.length)+' registros</span></div>'+
    (tab==="registry"?registryRows(rows):tab==="services"?serviceRows(rows):upcomingRows())+
    '<div class="vehicle-footer small-text">'+(tab==="registry"?"Selecciona una verificación o tenencia para registrar el trámite. Las fechas límite se capturan según cada vehículo.":tab==="services"?"Los importes de servicios programados no se suman al gasto realizado.":"Avisos por fecha límite (30 días) o kilometraje (500 km); se basan en fechas y kilometraje registrados.")+'</div></section>');
   $("vehicleAdd")?.addEventListener("click",()=>vehicleEditor());
   $("vehicleServiceAdd")?.addEventListener("click",()=>serviceEditor());
   $("vehicleExport")?.addEventListener("click",exportCSV);
   $("vehicleYearForm").onsubmit=e=>{e.preventDefault();const y=Number($("vehicleYear").value);if(y>=1900&&y<=2100){selectedYear=y;refresh()}};
   $("vehicleSearchForm")?.addEventListener("submit",e=>{e.preventDefault();search=$("vehicleSearch").value.trim();paint()});
   $("vehicleAdvisorFilter")?.addEventListener("change",e=>{advisorFilter=e.target.value;paint()});
   $("vehicleUnitFilter")?.addEventListener("change",e=>{vehicleFilter=e.target.value;paint()});
   document.querySelectorAll("[data-vehicle-tab]").forEach(b=>b.onclick=()=>{tab=b.dataset.vehicleTab;search="";paint()});
   bindRows($("view"));
  }
  async function render(k){const result=await rpc("vehicle_overview",{p_year:selectedYear});if(!isCurrent(k))return;data=result;paint()}
  function bindRows(root){
   root.querySelectorAll("[data-vehicle-open]").forEach(b=>b.onclick=()=>vehicleDetail(vehicle(b.dataset.vehicleOpen)));
   root.querySelectorAll("[data-vehicle-edit]").forEach(b=>b.onclick=()=>vehicleEditor(vehicle(b.dataset.vehicleEdit)));
   root.querySelectorAll("[data-vehicle-compliance]").forEach(b=>b.onclick=()=>{const [id,k]=b.dataset.vehicleCompliance.split(":");complianceEditor(vehicle(id),k,compliance(id,k))});
   root.querySelectorAll("[data-vehicle-service-view]").forEach(b=>b.onclick=()=>serviceDetail(data.services.find(s=>idEq(s.id,b.dataset.vehicleServiceView))));
   root.querySelectorAll("[data-vehicle-service-edit]").forEach(b=>b.onclick=()=>serviceEditor(data.services.find(s=>idEq(s.id,b.dataset.vehicleServiceEdit))));
  }
  function formDialog(title,kind,row,unit,fields,extras="",afterOpen=null){
   const isEdit=!!row;
   dialog(title,'<form id="vehicleForm"><div class="field-grid">'+fields+(isEdit?reasonField("Motivo de modificación"):"")+'</div>'+extras+'<div id="vehicleFormError" class="notice error" hidden></div><div class="dialog-actions">'+button("Cancelar","vehicleFormCancel","secondary")+'<button type="submit" class="primary">Guardar</button></div></form>');
   const f=$("vehicleForm"),save=f.querySelector('[type="submit"]'),err=$("vehicleFormError");
   $("vehicleFormCancel").onclick=()=>$("modal").close();
   if(afterOpen)afterOpen(f);
   f.onsubmit=async e=>{
    e.preventDefault();if(!f.reportValidity()||save.disabled)return;
    const raw=Object.fromEntries(new FormData(f));const reason=raw.audit_reason||"";delete raw.audit_reason;
    const target=unit?.id||raw.vehicle_id||null;delete raw.vehicle_id;
    err.hidden=true;save.disabled=true;
    try{await rpc("change_vehicle",{p_kind:kind,p_id:row?.id||null,p_vehicle:target,p_action:"save",p_data:raw,p_reason:reason});if(f.isConnected)$("modal").close();toast("Registro guardado en bitácora.");refresh()}
    catch(e){if(!err.isConnected){toast(errMsg(e));return}err.textContent=e.code==="23505"?"Ya existe un registro con esa placa, número de serie o periodo.":errMsg(e);err.hidden=false;save.disabled=false}
   };
  }
  function vehicleEditor(v=null){
   if(!can("vehicles","edit"))return;
   const a=[["","Sin asignar"],...data.advisors.map(a=>[a.id,a.name+" · "+a.code])];
   if(v?.advisor_id&&!data.advisors.some(a=>idEq(a.id,v.advisor_id)))a.push([v.advisor_id,advisorName(v)+" (no activo)"]);
   formDialog(v?"Modificar · "+v.plate:"Nuevo vehículo","vehicle",v,null,
    control("Automóvil / modelo","model",v?.model,"text",'required maxlength="100"')+
    control("Placa","plate",v?.plate,"text",'required minlength="3" maxlength="12"')+
    control("Número de serie (VIN)","vin",v?.vin,"text",'required minlength="17" maxlength="17"',true)+
    control("Año","model_year",v?.model_year||year(),"number",'required min="1900" max="2100" step="1"')+
    control("Kilometraje actual","odometer",v?.odometer,"number",'min="0" max="9999999" step="1"')+
    select("Asesor responsable","advisor_id",a,v?.advisor_id,true,false)+
    select("Estado","status",Object.entries(unitStates),v?.status||"operational",true)+notes(v?.notes));
  }
  function complianceEditor(v,k,c=null){
   if(!v)return;
   if(!can("vehicles","edit")){
    dialog(kinds[k]+" · "+v.plate,detail([["Ejercicio",selectedYear],["Estado",compLabel(c)],["Fecha de realización",date(c?.completed_on)],["Fecha límite",date(c?.due_on)],["Importe",fmtAmount(c?.amount)],["Folio",c?.reference||"—"],["Observaciones",c?.notes||"—"]])+(c&&can("vehicles","void")?'<div class="dialog-actions">'+button("Anular registro","vehicleCompVoid","danger-button")+'</div>':''));
    $("vehicleCompVoid")?.addEventListener("click",()=>voidRecord("compliance",c,v));return;
   }
   const yr=c?.record_year||selectedYear;
   formDialog(kinds[k]+" · "+v.plate+" · "+yr,"compliance",c,v,
    '<input type="hidden" name="record_year" value="'+yr+'"><input type="hidden" name="kind" value="'+k+'">'+
    select("Estado","status",Object.entries(complianceStates),c?.status||"pending",true)+
    control("Fecha límite (opcional)","due_on",c?.due_on,"date")+
    control("Fecha de realización","completed_on",c?.completed_on,"date",'max="'+today()+'"')+
    control("Importe (MXN)","amount",c?.amount,"number",'min="0" step="0.01" max="9999999999"')+
    control("Folio / referencia","reference",c?.reference,"text",'maxlength="150"')+notes(c?.notes),
    c&&can("vehicles","void")?'<div class="vehicle-void-link">'+button("Anular registro","vehicleCompVoid","subtle danger-text")+'</div>':"",
    f=>{const sync=()=>{const el=f.elements.completed_on;el.required=f.elements.status.value==="completed";el.disabled=!el.required};f.elements.status.addEventListener("change",sync);sync();$("vehicleCompVoid")?.addEventListener("click",()=>voidRecord("compliance",c,v))});
  }
  function serviceEditor(s=null,v=null){
   if(!can("vehicles","edit"))return;if(s)v=vehicle(s.vehicle_id);
   const picker=v?'<input type="hidden" name="vehicle_id" value="'+v.id+'"><div class="notice field full">'+esc(v.model+" · "+v.plate)+'</div>':select("Vehículo","vehicle_id",[["","Seleccionar vehículo"],...data.vehicles.map(x=>[x.id,x.model+" · "+x.plate])],"",true);
   formDialog(s?"Modificar servicio":"Registrar servicio","service",s,v,picker+
    select("Tipo de servicio","category",Object.entries(categories),s?.category||"preventive")+
    select("Estado","status",Object.entries(serviceStates),s?.status||"completed")+
    control("Descripción del servicio","description",s?.description,"text",'required minlength="2" maxlength="500"',true)+
    control("Fecha del servicio","service_on",s?.service_on||today(),"date","required")+
    control("Kilometraje al servicio","odometer",s?.odometer,"number",'min="0" max="9999999" step="1"')+
    control("Importe (MXN)","amount",s?.amount,"number",'min="0" step="0.01" max="9999999999"')+
    control("Taller / proveedor","provider",s?.provider,"text",'maxlength="150"')+
    control("Folio / factura","reference",s?.reference,"text",'maxlength="150"',true)+
    control("Próxima fecha recomendada","next_on",s?.next_on,"date")+
    control("Próximo kilometraje","next_km",s?.next_km,"number",'min="0" max="9999999" step="1"')+notes(s?.notes),
    s&&can("vehicles","void")?'<div class="vehicle-void-link">'+button("Anular servicio","vehicleServiceVoid","subtle danger-text")+'</div>':"",
    f=>{const sync=()=>{const el=f.elements.service_on;if(f.elements.status.value==="completed")el.max=today();else el.removeAttribute("max");f.elements.next_on.min=el.value||"";f.elements.next_km.min=f.elements.odometer.value||"0"};["status","service_on","odometer"].forEach(k=>f.elements[k].addEventListener("change",sync));sync();$("vehicleServiceVoid")?.addEventListener("click",()=>voidRecord("service",s,v))});
  }
  function serviceDetail(s){if(!s)return;const v=vehicle(s.vehicle_id);
   dialog("Servicio · "+v.plate,detail([["Vehículo",v.model+" · "+v.plate],["Tipo",categories[s.category]],["Servicio",s.description],["Estado",serviceStates[s.status]],["Fecha",date(s.service_on)],["Kilometraje",fmtKm(s.odometer)],["Importe",fmtAmount(s.amount)],["Taller",s.provider||"—"],["Folio",s.reference||"—"],["Próxima fecha",date(s.next_on)],["Próximo kilometraje",fmtKm(s.next_km)],["Observaciones",s.notes||"—"]])+'<div class="dialog-actions">'+(can("vehicles","void")?button("Anular","vehicleDetailVoid","danger-button"):"")+(can("vehicles","edit")?button("Modificar","vehicleDetailEdit"):"")+'</div>');
   $("vehicleDetailEdit")?.addEventListener("click",()=>serviceEditor(s,v));$("vehicleDetailVoid")?.addEventListener("click",()=>voidRecord("service",s,v));
  }
  async function vehicleDetail(v){
   if(!v)return;
   const request=++modalRequest;const title=v.model+" · "+v.plate;
   dialog(title,'<div class="loading">Cargando historial…</div>');
   try{
    const h=await rpc("vehicle_history",{p_vehicle:v.id});if(request!==modalRequest||!$("modal").open||$("modalTitle").textContent!==title)return;
    dialog(title,detail([["Placa",v.plate],["Número de serie (VIN)",v.vin],["Año",v.model_year],["Asesor responsable",advisorName(v)],["Kilometraje actual",fmtKm(v.odometer)],["Estado",unitStates[v.status]],["Observaciones",v.notes||"—"]])+
    '<div class="detail-actions">'+(can("vehicles","edit")?button("Modificar / reasignar","vehicleDetailEdit")+button("+ Servicio","vehicleDetailService","secondary"):"")+(can("vehicles","void")?button("Anular vehículo","vehicleDetailVoid","danger-button"):"")+'</div>'+
    '<section class="vehicle-history"><h3>Trámites · '+selectedYear+'</h3>'+Object.entries(kinds).map(([k,t])=>'<div class="vehicle-history-row"><div><strong>'+esc(t)+'</strong><small>'+esc(compLabel(compliance(v.id,k)))+'</small></div>'+compBtn(v,k)+'</div>').join("")+
    '<h3>Historial de trámites</h3>'+(h.compliance.length?h.compliance.map(c=>'<div class="vehicle-history-row"><div><strong>'+esc(c.record_year+" · "+kinds[c.kind])+'</strong><small>'+esc(date(c.completed_on)+" · "+fmtAmount(c.amount))+'</small></div><button class="secondary" data-vehicle-past-comp="'+c.id+'">'+esc(compLabel(c))+'</button></div>').join(""):'<p class="small-text">Sin trámites registrados.</p>')+
    '<h3>Historial de mantenimientos y servicios</h3>'+(h.services.length?h.services.map(s=>'<div class="vehicle-history-row"><div><strong>'+esc(categories[s.category]+" · "+s.description)+'</strong><small>'+esc(date(s.service_on)+" · "+fmtKm(s.odometer)+" · "+fmtAmount(s.amount))+'</small></div><button class="secondary" data-vehicle-past-service="'+s.id+'">Ver</button></div>').join(""):'<p class="small-text">Sin servicios registrados.</p>')+
    '<h3>Historial de responsables</h3>'+(h.responsibility.length?h.responsibility.map(a=>'<div class="vehicle-history-row"><div><strong>'+esc(a.advisor_name||"Sin asignar")+'</strong><small>'+esc(date(a.changed_at)+" · "+a.reason)+'</small>'+(a.previous_reference?'<small>Referencia anterior: '+esc(a.previous_reference)+'</small>':'')+'</div></div>').join(""):'<p class="small-text">Sin cambios de responsable.</p>')+'</section>');
    $("vehicleDetailEdit")?.addEventListener("click",()=>vehicleEditor(v));$("vehicleDetailService")?.addEventListener("click",()=>serviceEditor(null,v));$("vehicleDetailVoid")?.addEventListener("click",()=>voidRecord("vehicle",v,v));
    $("modalBody").querySelectorAll("[data-vehicle-past-comp]").forEach(b=>b.onclick=()=>{const c=h.compliance.find(c=>idEq(c.id,b.dataset.vehiclePastComp));complianceEditor(v,c.kind,c)});
    $("modalBody").querySelectorAll("[data-vehicle-past-service]").forEach(b=>b.onclick=()=>serviceDetail(h.services.find(s=>idEq(s.id,b.dataset.vehiclePastService))));
    bindRows($("modalBody"));
   }catch(e){if(request===modalRequest&&$("modal").open)$("modalBody").innerHTML='<div class="notice error">'+esc(errMsg(e))+'</div>'}
  }
  function voidRecord(kind,row,v){
   if(!can("vehicles","void"))return;
   dialog("Anular registro · "+v.plate,'<div class="notice">'+(kind==="vehicle"?"El automóvil se retirará del padrón activo; todos sus trámites y servicios permanecerán en el historial de la base.":"El registro dejará de aparecer en los listados activos y se conservará en el historial.")+'</div><form id="vehicleVoidForm">'+reasonField("Motivo de anulación")+'<div id="vehicleVoidError" class="notice error" hidden></div><div class="dialog-actions">'+button("Cancelar","vehicleVoidCancel","secondary")+'<button class="danger-button" type="submit">Confirmar anulación</button></div></form>');
   $("vehicleVoidCancel").onclick=()=>$("modal").close();
   $("vehicleVoidForm").onsubmit=async e=>{e.preventDefault();const f=e.currentTarget,b=f.querySelector("[type=submit]");b.disabled=true;try{await rpc("change_vehicle",{p_kind:kind,p_id:row.id,p_vehicle:v.id,p_action:"void",p_data:{},p_reason:f.elements.audit_reason.value.trim()});$("modal").close();toast("Registro anulado con historial.");refresh()}catch(e){$("vehicleVoidError").textContent=errMsg(e);$("vehicleVoidError").hidden=false;b.disabled=false}};
  }
  function exportCSV(){
   let rows;
   if(tab==="registry"){rows=[["AUTOMÓVIL","PLACA","NUM/SERIE","AÑO","VERIFICACIÓN 1","VERIFICACIÓN 2","TENENCIA","ASESOR","KILOMETRAJE","ESTADO"],...filteredVehicles().map(v=>[v.model,v.plate,v.vin,v.model_year,compLabel(compliance(v.id,"verification_1")),compLabel(compliance(v.id,"verification_2")),compLabel(compliance(v.id,"tenencia")),advisorName(v),v.odometer,unitStates[v.status]])]}
   else if(tab==="services"){rows=[["PLACA","FECHA","TIPO","DESCRIPCIÓN","ESTADO","KILOMETRAJE","TALLER","IMPORTE","PRÓXIMA FECHA","PRÓXIMO KM","FOLIO"],...filteredServices().map(s=>[vehicle(s.vehicle_id)?.plate,s.service_on,categories[s.category],s.description,serviceStates[s.status],s.odometer,s.provider,s.amount,s.next_on,s.next_km,s.reference])]}
   else{rows=[["PLACA","TIPO","FECHA","KILOMETRAJE","ORIGEN"],...data.upcoming.filter(u=>vehicleFilter==="all"||idEq(u.vehicle_id,vehicleFilter)).map(u=>[vehicle(u.vehicle_id)?.plate,categories[u.category],u.due_on,u.due_km,u.source==="scheduled"?"Programado":"Recomendado"])]}
   const safe=x=>{let t=String(x??"");if(/^[=+\-@\t\r]/.test(t))t="'"+t;return '"'+t.replaceAll('"','""')+'"'};
   const url=URL.createObjectURL(new Blob(["\ufeff"+rows.map(r=>r.map(safe).join(",")).join("\r\n")],{type:"text/csv;charset=utf-8"}));
   const a=document.createElement("a");a.href=url;a.download="JA_Vehiculos_"+tab+"_"+selectedYear+".csv";document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),3000);
  }
  return {render};
 }
 return {create};
})();
