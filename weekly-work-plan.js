"use strict";
(()=>{
 const days=["DOMINGO","LUNES","MARTES","MIÉRCOLES","JUEVES","VIERNES","SÁBADO"];
 const months=["ENERO","FEBRERO","MARZO","ABRIL","MAYO","JUNIO","JULIO","AGOSTO","SEPTIEMBRE","OCTUBRE","NOVIEMBRE","DICIEMBRE"];
 const fold=s=>s.normalize("NFD").replace(/[\u0300-\u036f]/g,"").toUpperCase();
 const clean=s=>String(s||"").replace(/\r\n?/g,"\n").split("\n").map(x=>x.trim()).filter(Boolean).join("\n").toLocaleUpperCase("es-MX");
 const dateAt=(start,i)=>{const d=new Date(start+"T00:00:00Z");d.setUTCDate(d.getUTCDate()+i);return d.toISOString().slice(0,10)};
 const pretty=s=>s.split("-").reverse().join("/");
 const weekdays=days.map(fold);
 const dayIndex=word=>weekdays.findIndex(d=>word.length>=3&&d.startsWith(word));
 const emoji=/[\p{Extended_Pictographic}\p{Emoji_Presentation}\p{Emoji_Modifier}\u200D\uFE0E\uFE0F]/u;
 const stripDecoration=t=>t.replace(/^[\s*_:\-–—\p{Extended_Pictographic}\p{Emoji_Presentation}\p{Emoji_Modifier}\u200D\uFE0E\uFE0F]+/u,"").trim();
 function dateParts(value){
   const dated=fold(value).replace(/\bDE(L)?\b/g," ").replace(/\s+/g," ").trim();
   if(!dated)return {};
   const n=dated.match(/^(\d{1,2})(?:\s*[/.-]\s*(\d{1,2})(?:\s*[/.-]\s*(\d{2,4}))?|\s+([A-Z]+)(?:\s+(\d{2,4}))?)?\s*$/);
   if(!n)return {invalid:true};
   let month=n[2]?Number(n[2]):null,year=n[3]||n[5]?Number(n[3]||n[5]):null,day=Number(n[1]);
   if(n[4]){month=months.findIndex(x=>n[4].length>=3&&x.startsWith(n[4]))+1;if(!month&&n[4].startsWith("SET"))month=9;}
   if(day<1||day>31||(month!==null&&(month<1||month>12)))return {invalid:true};
   if(year&&year<100)year+=2000;
   return {day,month,year};
 }
 function headerTail(value,allowInline){
   let suffix=value.trim().replace(/^[*]+|[*]+$/g,"").trim().replace(/:\s*$/,""),inline="";
   // Emoji decorations may separate the day/date from content on the same line.
   // Do not strip emojis from later route text; only the separator at the heading.
   const decorated=suffix.search(emoji);
   if(/^[:–—-]/.test(suffix)){inline=stripDecoration(suffix);suffix="";}
   else if(decorated>=0){
    const before=suffix.slice(0,decorated).trim().replace(/[:–—-]\s*$/,"").trim();
    if(!before||/^\d/.test(before)){inline=stripDecoration(suffix.slice(decorated));suffix=before;}
    else {inline=stripDecoration(suffix);suffix="";}
   } else {
    const sep=suffix.match(/^(.*?)\s*[:–—]\s*(.+)$/);
    if(sep&&/^\d/.test(sep[1])){suffix=sep[1].trim();inline=stripDecoration(sep[2]);}
    else if(suffix&&!/^\d/.test(suffix)){
     if(allowInline){inline=suffix;suffix="";}else return null;
    }
   }
   return {...dateParts(suffix),inline};
 }
 function heading(line){
   // WhatsApp bullets, stars and accents; accept abbreviated weekday names.
   const raw=line.trim().replace(/^[^\p{L}\d]+/u,"");
   // "Domingo a sábado", "martes 29 al sábado 2 de enero",
   // and ranges with explicit months or numeric dates on both endpoints.
   const range=raw.match(/^(?:DE(?:L)?\s+)?([\p{L}]+)\.?(?:\s+(\d.*?))?(?:\s+(?:A|AL|HASTA)\s+|\s*[-–—]\s*)([\p{L}]+)\.?(.*)$/iu);
   if(range){
    const index=dayIndex(fold(range[1])),end=dayIndex(fold(range[3]));
    if(index>=0&&end>=0){
     const from=dateParts(range[2]||""),to=headerTail(range[4],true);
     return {index,end,...from,endDate:to,inline:to?.inline||""};
    }
   }
   const m=raw.match(/^([\p{L}]+)\.?\s*(.*)$/u);
   if(!m)return null;
   const word=fold(m[1]),index=dayIndex(word);
   if(index<0)return null;
   const tail=headerTail(m[2],fold(days[index])===word||raw!==line.trim());
   return tail?{index,...tail}:null;
 }
 function parse(text,start){
   const values={},errors=[],preamble=[];let block=null;
   function finish(){
    if(!block)return;
    const val=clean(block.lines.join("\n")),last=block.end??block.index;
    if(last<block.index){errors.push("El rango "+days[block.index]+" a "+days[last]+" atraviesa otra semana. Usa un rango de domingo a sábado.");return;}
    const verifyDate=(index,parts)=>{
     if(!parts)return true;
     const iso=dateAt(start,index),[y,m,d]=iso.split("-").map(Number);
     if(parts.invalid){errors.push(days[index]+": no pude interpretar la fecha del encabezado.");return false;}
     if(parts.day!==undefined&&(parts.day!==d||(parts.month!==null&&parts.month!==m)||(parts.year!==null&&parts.year!==y))){errors.push(days[index]+": la fecha del mensaje no coincide con "+pretty(iso)+".");return false;}
     return true;
    };
    if(!verifyDate(block.index,block)||!verifyDate(last,block.endDate))return;
    if(!val){errors.push(days[block.index]+": no contiene texto de trabajo.");return;}
    if(val.length>2000){errors.push(days[block.index]+": el texto supera 2,000 caracteres.");return;}
    for(let i=block.index;i<=last;i++){
     if(values[i]!==undefined){errors.push(days[i]+": aparece más de una vez.");continue;}
     values[i]=val;
    }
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
 const blocksAssignment=text=>/^(NADA AGENDADO|PERMISO|NO TRABAJO|VACACIONES|DESCANSO)( (NADA AGENDADO|PERMISO|NO TRABAJO|VACACIONES|DESCANSO))*$/.test(String(text||"").toLocaleUpperCase("es-MX").replace(/[^\p{L}\p{N}]+/gu," ").trim());
 window.JA_WORK_PLAN={parse,clean,days,dateAt,blocksAssignment};
})();
