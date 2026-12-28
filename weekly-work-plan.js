"use strict";
(()=>{
 const days=["DOMINGO","LUNES","MARTES","MIÉRCOLES","JUEVES","VIERNES","SÁBADO"];
 const months=["ENERO","FEBRERO","MARZO","ABRIL","MAYO","JUNIO","JULIO","AGOSTO","SEPTIEMBRE","OCTUBRE","NOVIEMBRE","DICIEMBRE"];
 const fold=s=>s.normalize("NFD").replace(/[\u0300-\u036f]/g,"").toUpperCase();
 const clean=s=>String(s||"").replace(/\r\n?/g,"\n").split("\n").map(x=>x.trim()).filter(Boolean).join("\n").toLocaleUpperCase("es-MX");
 const dateAt=(start,i)=>{const d=new Date(start+"T00:00:00Z");d.setUTCDate(d.getUTCDate()+i);return d.toISOString().slice(0,10)};
 const pretty=s=>s.split("-").reverse().join("/");
 function heading(line){
   // WhatsApp bullets, stars and accents; accept abbreviated Wednesday and Saturday.
   const raw=line.trim().replace(/^[^\p{L}\d]+/u,""),m=raw.match(/^([\p{L}]+)\.?\s*(.*)$/u);
   if(!m)return null;
   const word=fold(m[1]);
   const index=["DOMINGO","LUNES","MARTES","MIERCOLES","JUEVES","VIERNES","SABADO"].findIndex(d=>word.length>=3&&d.startsWith(word));
   if(index<0)return null;
   let suffix=m[2].trim().replace(/^[*]+|[*]+$/g,"").trim().replace(/:\s*$/,""),inline="";
   // Do not strip punctuation from the actual route payload.
   if(/^[:–—-]/.test(suffix)){inline=suffix.replace(/^[:–—-]\s*/,"");suffix="";}
   else {const sep=suffix.match(/^(.*?)\s*[:–—]\s*(.+)$/);if(sep){suffix=sep[1].trim();inline=sep[2];}}
   if(!suffix)return {index,inline};
   const dated=fold(suffix).replace(/\bDE(L)?\b/g," ").replace(/\s+/g," ").trim();
   let n=dated.match(/^(\d{1,2})(?:\s*[/.-]\s*(\d{1,2})(?:\s*[/.-]\s*(\d{2,4}))?|\s+([A-Z]+)(?:\s+(\d{2,4}))?)?\s*$/);
   if(!n)return /^\d/.test(dated)?{index,inline,invalid:true}:null;
   let month=n[2]?Number(n[2]):null,year=n[3]||n[5]?Number(n[3]||n[5]):null;
   if(n[4]){month=months.findIndex(x=>n[4].length>=3&&x.startsWith(n[4]))+1;if(!month&&n[4].startsWith("SET"))month=9;}
   if(year&&year<100)year+=2000;
   return {index,inline,day:Number(n[1]),month,year};
 }
 function parse(text,start){
   const values={},errors=[],preamble=[];let block=null;
   function finish(){
    if(!block)return;
    const val=clean(block.lines.join("\n")),iso=dateAt(start,block.index),[y,m,d]=iso.split("-").map(Number);
    if(block.invalid){errors.push(days[block.index]+": no pude interpretar la fecha del encabezado.");return;}
    if(block.day!==undefined&&(block.day!==d||(block.month!==null&&block.month!==m)||(block.year!==null&&block.year!==y))){errors.push(days[block.index]+": la fecha del mensaje no coincide con "+pretty(iso)+".");return;}
    if(!val){errors.push(days[block.index]+": no contiene texto de trabajo.");return;}
    if(val.length>2000){errors.push(days[block.index]+": el texto supera 2,000 caracteres.");return;}
    if(values[block.index]!==undefined){errors.push(days[block.index]+": aparece más de una vez.");return;}
    values[block.index]=val;
   }
   for(const line of String(text||"").replace(/\r\n?/g,"\n").split("\n")){
    const h=heading(line);
    if(h){finish();block={...h,lines:h.inline?[h.inline]:[]};}
    else if(block)block.lines.push(line);
    else if(line.trim())preamble.push(line);
   }
   finish();
   if(!Object.keys(values).length&&!errors.length)errors.push("No encontré encabezados de días. Pega el mensaje con DOMINGO, LUNES, MARTES…");
   if(preamble.length)errors.push("Hay texto antes del primer día. Revisa el mensaje o asigna ese texto manualmente.");
   return {values,errors};
 }
 window.JA_WORK_PLAN={parse,clean,days,dateAt};
})();
