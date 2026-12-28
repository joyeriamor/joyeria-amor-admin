"use strict";
(()=>{
// Small, dependency-free Excel and PDF exports for the validated weekly snapshot.
const days=["Domingo","Lunes","Martes","Miércoles","Jueves","Viernes","Sábado"];
const states={solo:"Sale solo",no_outing:"No sale",off:"Descanso",leave:"Permiso",pending:"Pendiente"};
const dayDate=(s,n)=>{const d=new Date(s+"T00:00:00Z");d.setUTCDate(d.getUTCDate()+n);return d.toISOString().slice(0,10)};
const fmt=s=>s.split("-").reverse().join("/");
function matrix(data){
 if(!data?.can_export||!data.week)throw new Error("La semana aún no puede exportarse.");
 const w=data.week,dd=Array.from({length:w.day_count},(_,i)=>i),members=data.members,assignments=data.assignments;
 const get=id=>members.find(m=>m.employee_id===id),advisors=members.filter(m=>m.staff_kind==="advisor"),routes=advisors.filter(m=>!m.team_lead_id||m.team_lead_id===m.employee_id).map(m=>{
 const group=m.team_lead_id?advisors.filter(a=>a.team_lead_id===m.team_lead_id):null;
 return group?{...m,employee_name:m.route_name,employee_code:group.map(a=>a.employee_name+" ("+a.employee_code+")").join("\n"),group}:m;
 }).sort((a,b)=>a.employee_name.localeCompare(b.employee_name,"es")),routeName=id=>{const a=get(id);return a?.route_name||a?.employee_name||"Asesor"},rec=(d,id)=>assignments.find(a=>a.day_index===d&&a.employee_id===id&&!["solo","no_outing"].includes(a.state)),decision=(d,id)=>assignments.find(a=>a.day_index===d&&a.employee_id===id&&["solo","no_outing"].includes(a.state));
 const head=dd.map(i=>days[i]+"\n"+fmt(dayDate(w.starts_on,i)));
 const teams=[["Asesor / ruta",...head],...routes.map(m=>[m.employee_name+"\n"+m.employee_code,...dd.map(d=>{
  const group=m.group||[m],away=group.filter(p=>rec(d,p.employee_id)?.state==="assigned"),support=away.map(p=>p.employee_name+" - APOYO A "+routeName(rec(d,p.employee_id).advisor_id));
  const t=assignments.filter(a=>a.day_index===d&&a.state==="assigned"&&a.advisor_id===m.employee_id).map(a=>{const p=get(a.employee_id);return (p?.employee_name||"")+(p?.staff_kind==="advisor"?" (ASESOR)":"")});
  const state=decision(d,m.employee_id)?.state;
  const base=away.length===group.length?"Apoyo a otro equipo":(data.plans||[]).some(p=>p.advisor_id===m.employee_id&&p.day_index===d&&p.blocks_assignment)?"No sale (plan)":t.length?t.join("\n"):m.group&&state==="solo"?"Salen sin asistentes":m.group&&state==="no_outing"?"No salen":states[state||"pending"];
  return [base,...support].join("\n")
 })])];
 const assistants=[["Asistente / apoyo",...head],...members.filter(m=>m.staff_kind==="assistant"||assignments.some(a=>a.employee_id===m.employee_id&&a.state==="assigned")).map(m=>[m.employee_name+(m.staff_kind==="advisor"?" (ASESOR)":"")+"\n"+m.employee_code,...dd.map(d=>{const a=rec(d,m.employee_id);return a?.state==="assigned"?routeName(a.advisor_id):m.staff_kind==="advisor"?"—":states[a?.state||"pending"]})])];
 const range=fmt(w.starts_on)+" al "+fmt(dayDate(w.starts_on,w.day_count-1));
 const sections=[{name:"Equipos",title:"Equipos por asesor o ruta",rows:teams},{name:"Asistentes",title:"Distribución de asistentes",rows:assistants}];
 const plans=[["Asesor / ruta","Día y fecha","Plan de trabajo"]];
 for(const route of routes)for(const d of dd){
  const plan=(data.plans||[]).find(p=>p.advisor_id===route.employee_id&&p.day_index===d);
  if(!plan)continue;
  const lines=wrap(plan.plan_text,500,8.5);
  for(let i=0;i<lines.length;i+=15)plans.push([route.employee_name,days[d]+" "+fmt(dayDate(w.starts_on,d)),lines.slice(i,i+15).join("\n")]);
 }
 if(plans.length>1)sections.push({name:"Plan de trabajo",title:"Planes de trabajo por asesor o ruta",rows:plans,detail:true});
 return {range,start:w.starts_on,revision:w.revision,sections};
}
const xml=s=>String(s??"").replace(/[\x00-\x08\x0B\x0C\x0E-\x1F]/g,"").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&apos;");
const declaration='<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const ss='http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const rel='http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const pkg='http://schemas.openxmlformats.org/package/2006/relationships';
const col=n=>String.fromCharCode(65+n);
function sheetXml(section,report){
 const last=col(section.rows[0].length-1);
 const widths=section.detail?[34,23,98]:[32,...Array(section.rows[0].length-1).fill(27)];
 const values=[["Joyería Amor · "+section.title],["Semana del "+report.range+" · Revisión "+report.revision],...section.rows];
 const rowXml=values.map((r,i)=>{
  const h=i===0?32:i===1?25:i===2?34:Math.min(395,Math.max(32,...r.map((v,j)=>String(v).split("\n").reduce((s,l)=>s+Math.max(1,Math.ceil(l.length/(widths[j]-4))),0)*17+8)));
  return '<row r="'+(i+1)+'" ht="'+h+'" customHeight="1">'+r.map((v,j)=>{const style=i===0?1:i===1?2:i===2?3:j===0?4:v==="Pendiente"?7:["No sale","No sale (plan)","Sale solo","Descanso","Permiso"].includes(v)?6:5;return '<c r="'+col(j)+(i+1)+'" t="inlineStr" s="'+style+'"><is><t xml:space="preserve">'+xml(v)+'</t></is></c>'}).join("")+'</row>';
 }).join("");
 return declaration+'<worksheet xmlns="'+ss+'"><dimension ref="A1:'+last+values.length+'"/><sheetViews><sheetView workbookViewId="0"><pane xSplit="1" ySplit="3" topLeftCell="B4" activePane="bottomRight" state="frozen"/><selection pane="bottomRight" activeCell="B4" sqref="B4"/></sheetView></sheetViews><sheetFormatPr defaultRowHeight="18"/><cols>'+widths.map((w,i)=>'<col min="'+(i+1)+'" max="'+(i+1)+'" width="'+w+'" customWidth="1"/>').join("")+'</cols><sheetData>'+rowXml+'</sheetData><mergeCells count="2"><mergeCell ref="A1:'+last+'1"/><mergeCell ref="A2:'+last+'2"/></mergeCells><pageMargins left="0.25" right="0.25" top="0.4" bottom="0.4" header="0.2" footer="0.2"/><pageSetup orientation="landscape" paperSize="9" fitToWidth="1" fitToHeight="0"/></worksheet>';
}
const styles=declaration+'<styleSheet xmlns="'+ss+'"><fonts count="4"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="19"/><color rgb="FFAD125E"/><name val="Calibri"/></font><font><sz val="11"/><color rgb="FF5E5963"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font></fonts><fills count="6"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFBB1464"/><bgColor indexed="64"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFF9E7F0"/><bgColor indexed="64"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFF2F1F4"/><bgColor indexed="64"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFFF1D3"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border><border><left style="thin"><color rgb="FFDED9E2"/></left><right style="thin"><color rgb="FFDED9E2"/></right><top style="thin"><color rgb="FFDED9E2"/></top><bottom style="thin"><color rgb="FFDED9E2"/></bottom><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="8"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/>'+[[3,2],[0,0],[0,3],[2,4],[0,5]].map(([font,fill])=>'<xf numFmtId="0" fontId="'+font+'" fillId="'+fill+'" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment wrapText="1" vertical="center"/></xf>').join("")+'</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>';
function crc32(data){let c=0xffffffff;for(const b of data){c^=b;for(let i=0;i<8;i++)c=(c>>>1)^(c&1?0xedb88320:0)}return (c^0xffffffff)>>>0}
const encode=s=>new TextEncoder().encode(s);
function zip(files){
 const chunks=[],central=[];let offset=0,cSize=0;
 function bytes(length,write){const b=new Uint8Array(length);write(new DataView(b.buffer));return b}
 for(const [path,content] of Object.entries(files)){
  const name=encode(path),body=encode(content),crc=crc32(body);
  const l=bytes(30,v=>{v.setUint32(0,0x04034b50,true);v.setUint16(4,20,true);v.setUint16(6,0x800,true);v.setUint16(12,33,true);v.setUint32(14,crc,true);v.setUint32(18,body.length,true);v.setUint32(22,body.length,true);v.setUint16(26,name.length,true)});
  const c=bytes(46,v=>{v.setUint32(0,0x02014b50,true);v.setUint16(4,20,true);v.setUint16(6,20,true);v.setUint16(8,0x800,true);v.setUint16(14,33,true);v.setUint32(16,crc,true);v.setUint32(20,body.length,true);v.setUint32(24,body.length,true);v.setUint16(28,name.length,true);v.setUint32(42,offset,true)});
  chunks.push(l,name,body);central.push(c,name);offset+=l.length+name.length+body.length;cSize+=c.length+name.length;
 }
 const n=Object.keys(files).length,end=bytes(22,v=>{v.setUint32(0,0x06054b50,true);v.setUint16(8,n,true);v.setUint16(10,n,true);v.setUint32(12,cSize,true);v.setUint32(16,offset,true)});
 const out=new Uint8Array(offset+cSize+end.length);let at=0;for(const c of [...chunks,...central,end]){out.set(c,at);at+=c.length}return out;
}
function buildXlsx(data){
 const r=matrix(data),parts=Object.fromEntries(r.sections.map((s,i)=>["xl/worksheets/sheet"+(i+1)+".xml",sheetXml(s,r)]));
 return zip({
 "[Content_Types].xml":declaration+'<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'+r.sections.map((s,i)=>'<Override PartName="/xl/worksheets/sheet'+(i+1)+'.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>').join("")+'</Types>',
 "_rels/.rels":declaration+'<Relationships xmlns="'+pkg+'"><Relationship Id="rId1" Type="'+rel+'/officeDocument" Target="xl/workbook.xml"/></Relationships>',
 "xl/workbook.xml":declaration+'<workbook xmlns="'+ss+'" xmlns:r="'+rel+'"><sheets>'+r.sections.map((s,i)=>'<sheet name="'+xml(s.name)+'" sheetId="'+(i+1)+'" r:id="rId'+(i+1)+'"/>').join("")+'</sheets></workbook>',
 "xl/_rels/workbook.xml.rels":declaration+'<Relationships xmlns="'+pkg+'">'+r.sections.map((s,i)=>'<Relationship Id="rId'+(i+1)+'" Type="'+rel+'/worksheet" Target="worksheets/sheet'+(i+1)+'.xml"/>').join("")+'<Relationship Id="rId'+(r.sections.length+1)+'" Type="'+rel+'/styles" Target="styles.xml"/></Relationships>',
 "xl/styles.xml":styles,...parts
 });
}
// PDF with landscape pages, repeated column headings, and row-aware pagination.
function pdfHex(s){return "<"+Array.from(String(s??"").replace(/[–—]/g,"-").replace(/…/g,"...")).map(c=>{const n=c.codePointAt(0);return (n>=32&&n<=255?n:63).toString(16).padStart(2,"0")}).join("")+">"}
function approxWidth(s,size){let w=0;for(const c of s)w+=/[ilI1\s.,:;|!']/u.test(c)?.28:/[mMwW]/u.test(c)?.83:/[A-ZÁÉÍÓÚÑ0-9]/u.test(c)?.64:.52;return w*size}
function wrap(s,max,size){
 const lines=[];for(const paragraph of String(s??"").split("\n")){let line="";for(const word of paragraph.split(/\s+/)){if(!word)continue;if(approxWidth((line?line+" ":"")+word,size)<=max){line+=(line?" ":"")+word;continue}if(line){lines.push(line);line=""}let segment="";for(const ch of word){if(segment&&approxWidth(segment+ch,size)>max){lines.push(segment);segment=""}segment+=ch}line=segment}lines.push(line)}return lines.length?lines:[""];
}
function buildPdf(data){
 const report=matrix(data),W=842,H=595,pad=24,bodyW=W-2*pad,first=142,others=(bodyW-first)/data.week.day_count;
 const pages=[];let out=[],y=0,n=0;
 const rgb=(r,g,b)=>[r,g,b].map(v=>(v/255).toFixed(3)).join(" ");
 const ink=rgb(32,27,37),accent=rgb(183,20,100),gray=rgb(99,94,106);
 const txt=(x,b,s,size=9,bold=false,color=ink)=>out.push("BT /"+(bold?"F2":"F1")+" "+size+" Tf "+color+" rg 1 0 0 1 "+x.toFixed(2)+" "+b.toFixed(2)+" Tm "+pdfHex(s)+" Tj ET");
 const rect=(x,b,w,h,fill,line=true)=>out.push("q "+fill+" rg "+(line?rgb(215,210,220)+" RG 0.45 w ":"")+[x,b,w,h].map(v=>v.toFixed(2)).join(" ")+" re "+(line?"B":"f")+" Q");
 const widthsFor=s=>s.detail?[175,112,bodyW-287]:[first,...Array(data.week.day_count).fill(others)];
 const row=(section,values,header=false)=>{
  const widths=widthsFor(section),size=header?9.5:8.5,lineHeight=11.2,lines=values.map((v,i)=>wrap(v,widths[i]-12,size)),h=Math.max(header?34:28,...lines.map(a=>a.length*lineHeight+13));let x=pad;
  for(let i=0;i<values.length;i++){
   let fill=header?accent:i===0?rgb(245,243,246):values[i]==="Pendiente"?rgb(255,243,215):Object.values(states).includes(values[i])?rgb(251,250,252):rgb(253,235,245);
   rect(x,y-h,widths[i],h,fill,true);for(let j=0;j<lines[i].length;j++)txt(x+6,y-12-j*lineHeight,lines[i][j],size,header||i===0,header?"1 1 1":ink);
   x+=widths[i];
  }y-=h;
 };
 function finish(){if(!out.length)return;txt(pad,17,"Joyería Amor · Trabajo por semana",8,false,gray);txt(W-pad-52,17,"Pág. "+n,8,false,gray);pages.push(out.join("\n"));out=[]}
 function start(section){finish();n++;rect(0,0,W,H,"1 1 1",false);txt(pad,H-31,"JOYERÍA AMOR",16,true,accent);txt(pad,H-51,section.title,13,true);txt(W-pad-265,H-31,"Semana: "+report.range,10,false,gray);txt(W-pad-265,H-47,"Revisión "+report.revision,9,false,gray);y=H-65;row(section,section.rows[0],true)}
 for(const section of report.sections){start(section);for(const values of section.rows.slice(1)){const widths=widthsFor(section);const height=Math.max(28,...values.map((v,i)=>wrap(v,widths[i]-12,8.5).length*11.2+13));if(y-height<35)start(section);row(section,values)}}finish();
 const objects=[null,"<< /Type /Catalog /Pages 2 0 R >>",null,"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>","<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"],kids=[];
 for(const content of pages){const pid=objects.length,cid=pid+1;kids.push(pid+" 0 R");objects.push("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 "+W+" "+H+"] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents "+cid+" 0 R >>","<< /Length "+content.length+" >>\nstream\n"+content+"\nendstream")}
 objects[2]="<< /Type /Pages /Kids ["+kids.join(" ")+"] /Count "+kids.length+" >>";
 let pdf="%PDF-1.4\n",off=[0];for(let i=1;i<objects.length;i++){off[i]=pdf.length;pdf+=i+" 0 obj\n"+objects[i]+"\nendobj\n"}const xref=pdf.length;pdf+="xref\n0 "+objects.length+"\n0000000000 65535 f \n"+off.slice(1).map(v=>String(v).padStart(10,"0")+" 00000 n \n").join("")+"trailer\n<< /Size "+objects.length+" /Root 1 0 R >>\nstartxref\n"+xref+"\n%%EOF\n";return pdf;
}
function download(type,data){
 const content=type==="xlsx"?buildXlsx(data):buildPdf(data),url=URL.createObjectURL(new Blob([content],{type:type==="xlsx"?"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":"application/pdf"})),a=document.createElement("a");
 a.href=url;a.download="JA_Trabajo_por_semana_"+data.week.starts_on+"."+type;document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),3000);
}
window.JA_WEEK_EXPORT={download,buildXlsx,buildPdf};
})();
