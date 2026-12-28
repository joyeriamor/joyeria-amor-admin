-- Support assignments are individual; route decisions retain their existing records.
create table public.work_week_advisor_support (like public.work_week_assignments including all);
alter table public.work_week_advisor_support add constraint support_only_assigned check(state='assigned'),
 add foreign key(week_id,employee_id) references public.work_week_members(week_id,employee_id),
 add foreign key(week_id,advisor_id) references public.work_week_members(week_id,employee_id);
alter table public.work_week_advisor_support enable row level security;
revoke all on public.work_week_advisor_support from public,anon,authenticated;
create trigger record_audit after insert or update of voided_at on public.work_week_advisor_support for each row execute function private.audit_operation();
create view private.work_week_all_assignments with (security_invoker=true) as
select * from public.work_week_assignments union all select * from public.work_week_advisor_support;
revoke all on private.work_week_all_assignments from public,anon,authenticated;
create or replace function private.work_week_days(p_week bigint) returns table(day_index integer,work_date date,advisor_total integer,advisor_ready integer,assistant_total integer,assistant_ready integer,assigned integer,teams integer,complete boolean)
language sql stable security definer set search_path='' as $$
 with w as (select * from public.work_weeks where id=p_week and voided_at is null),
 roster as (select * from public.work_week_members where week_id=p_week),
 blocked as materialized (select p.advisor_id,p.day_index from public.work_week_plans p where p.week_id=p_week and p.voided_at is null and private.work_plan_blocks_assignment(p.plan_text)),
 times as (select w.starts_on+i as dt,i,w.completion_rule from w cross join lateral generate_series(0,(w.day_count-1)::integer) i),
 counts as (
 select t.i,t.dt,t.completion_rule,
  (select count(*)::int from roster r where r.staff_kind='advisor') as a_total,
  (select count(*)::int from roster r where r.staff_kind='assistant') as s_total,
  (select count(*)::int from roster r where r.staff_kind='advisor' and
   case when exists(select 1 from public.work_week_advisor_support x where x.week_id=p_week and x.day_index=t.i and x.employee_id=r.employee_id and x.voided_at is null) then true
   when exists(select 1 from blocked b where b.advisor_id=coalesce(r.team_lead_id,r.employee_id) and b.day_index=t.i)
   then not exists(select 1 from private.work_week_all_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and x.state='assigned' and x.advisor_id=coalesce(r.team_lead_id,r.employee_id))
   else exists(select 1 from private.work_week_all_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and (x.advisor_id=coalesce(r.team_lead_id,r.employee_id) or (x.employee_id=coalesce(r.team_lead_id,r.employee_id) and x.state in ('solo','no_outing')))) end) as a_ready,
  (select count(*)::int from roster r where r.staff_kind='assistant' and exists (
    select 1 from private.work_week_all_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and x.employee_id=r.employee_id and x.state in ('assigned','off','leave'))) as s_ready,
  (select count(*)::int from private.work_week_all_assignments x where x.week_id=p_week and x.day_index=t.i and x.state='assigned' and x.voided_at is null and exists(select 1 from roster r where r.employee_id=x.employee_id and r.staff_kind='assistant')) a_count,
  (select count(distinct x.advisor_id)::int from private.work_week_all_assignments x where x.week_id=p_week and x.day_index=t.i and x.state='assigned' and x.voided_at is null) t_count
 from times t
 )
 select i,dt,a_total,a_ready,s_total,s_ready,a_count,t_count,
 case completion_rule
  when 'full_staff' then a_total>0 and s_total>0 and a_ready=a_total and s_ready=s_total
  when 'advisors' then a_total>0 and a_ready=a_total
  when 'teams' then t_count>0
  else false end
 from counts order by i
$$;

create or replace function private.work_week_snapshot(p_week bigint) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare w public.work_weeks%rowtype; days jsonb; ready boolean;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null;
 if not found then raise exception 'La plantilla no existe o fue anulada';end if;
 select coalesce(jsonb_agg(to_jsonb(d) order by d.day_index),'[]'::jsonb),coalesce(bool_and(d.complete),false) into days,ready from private.work_week_days(w.id) d;
 return jsonb_build_object('week',jsonb_build_object('id',w.id,'starts_on',w.starts_on,'day_count',w.day_count,'completion_rule',w.completion_rule,'revision',w.revision),
 'members',coalesce((select jsonb_agg(jsonb_build_object('employee_id',m.employee_id,'staff_kind',m.staff_kind,'employee_code',m.employee_code,'employee_name',m.employee_name,'route_id',m.route_id,'route_name',m.route_name,'team_lead_id',m.team_lead_id) order by m.staff_kind,m.employee_name,m.employee_id) from public.work_week_members m where m.week_id=w.id),'[]'::jsonb),
 'assignments',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'day_index',a.day_index,'employee_id',a.employee_id,'state',a.state,'advisor_id',a.advisor_id) order by a.day_index,a.employee_id) from private.work_week_all_assignments a where a.week_id=w.id and a.voided_at is null),'[]'::jsonb),
 'plans',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'day_index',p.day_index,'advisor_id',p.advisor_id,'plan_text',p.plan_text,'blocks_assignment',private.work_plan_blocks_assignment(p.plan_text)) order by p.advisor_id,p.day_index) from public.work_week_plans p where p.week_id=w.id and p.voided_at is null),'[]'::jsonb),'days',days,'can_export',ready);
end;$$;

create or replace function private.change_work_assignment(p_week bigint,p_revision integer,p_day integer,p_employee bigint,p_state text,p_advisor bigint,p_reason text,p_confirm boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; prev public.work_week_assignments%rowtype; target_decision public.work_week_assignments%rowtype; who public.work_week_members%rowtype; target public.work_week_members%rowtype; previous_advisor text; why text; context text; anchor bigint; support boolean:=false;
begin
 if (select auth.uid()) is null then raise exception 'Sin sesión' using errcode='42501';end if;
 if not private.can_change('weekly_work',case when p_state in ('pending','clear_decision') then 'void' else 'edit' end) then raise exception 'Sin permiso para esta operación' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found then raise exception 'No existe la plantilla';end if;
 if p_revision is distinct from w.revision then raise exception 'La plantilla cambió en otro equipo. Actualiza y vuelve a intentarlo.' using errcode='40001';end if;
 if p_day is null or p_day<0 or p_day>=w.day_count then raise exception 'Día fuera de la semana';end if;
 select * into who from public.work_week_members where week_id=w.id and employee_id=p_employee;
 if not found then raise exception 'Empleado fuera de esta plantilla';end if;
 anchor:=coalesce(who.team_lead_id,who.employee_id);
 if who.staff_kind='advisor' then
  support:=p_state='assigned' or (p_state='pending' and exists(select 1 from public.work_week_advisor_support x where x.week_id=w.id and x.day_index=p_day and x.employee_id=p_employee and x.voided_at is null));
  if not support then p_employee:=anchor; select * into who from public.work_week_members where week_id=w.id and employee_id=anchor;end if;
  if p_state='clear_decision' then p_state:='pending';end if;
 end if;
 if p_state='assigned' and p_advisor is not null then
  select * into target from public.work_week_members where week_id=w.id and employee_id=p_advisor and staff_kind='advisor';
  if not found then raise exception 'Asesor fuera de esta plantilla';end if;
  p_advisor:=coalesce(target.team_lead_id,target.employee_id);
 end if;
 if p_state is null or (who.staff_kind='assistant' and p_state not in ('pending','assigned','off','leave')) or (who.staff_kind='advisor' and p_state not in ('pending','solo','no_outing','assigned')) then raise exception 'Estado no válido para el puesto';end if;
 if (p_state='assigned') is distinct from (p_advisor is not null) then raise exception 'Indica un asesor válido';end if;
 if p_state in ('assigned','solo') and exists(
  select 1 from public.work_week_plans p where p.week_id=w.id and p.day_index=p_day and p.advisor_id=case when p_state='assigned' then p_advisor else p_employee end
   and p.voided_at is null and private.work_plan_blocks_assignment(p.plan_text)
 ) then raise exception 'Este día está bloqueado por el plan de trabajo. No se puede asignar asistentes ni marcar una salida.';end if;
 if support then
  select * into prev from public.work_week_advisor_support where week_id=w.id and day_index=p_day and employee_id=p_employee and voided_at is null;
 else
  select * into prev from public.work_week_assignments where week_id=w.id and day_index=p_day and employee_id=p_employee and voided_at is null;
 end if;
 if p_state='pending' and prev.id is null then return private.work_week_snapshot(w.id);end if;
 if prev.id is not null and (prev.state,prev.advisor_id) is not distinct from (p_state,p_advisor) then return private.work_week_snapshot(w.id);end if;
 if who.staff_kind='advisor' and p_state in ('solo','no_outing') and exists(select 1 from private.work_week_all_assignments a where a.week_id=w.id and a.day_index=p_day and a.advisor_id=p_employee and a.voided_at is null) then
  raise exception 'Primero desasigna o mueve los asistentes de este asesor.';
 end if;
 if p_state='assigned' then
  if support then
   if anchor=p_advisor then raise exception 'Un asesor no puede apoyarse a sí mismo ni a su propia ruta';end if;
   if exists(select 1 from public.work_week_plans p where p.week_id=w.id and p.advisor_id=anchor and p.day_index=p_day and p.voided_at is null and private.work_plan_blocks_assignment(p.plan_text) and upper(p.plan_text)~'(PERMISO|VACACIONES|DESCANSO)') then raise exception 'El asesor tiene permiso, vacaciones o descanso. Corrige su plan antes de asignarlo como apoyo.';end if;
   if not exists(select 1 from public.work_week_members r where r.week_id=w.id and r.staff_kind='advisor' and coalesce(r.team_lead_id,r.employee_id)=anchor and r.employee_id<>p_employee
    and not exists(select 1 from public.work_week_advisor_support x where x.week_id=w.id and x.day_index=p_day and x.employee_id=r.employee_id and x.voided_at is null))
    and (exists(select 1 from public.work_week_plans p where p.week_id=w.id and p.advisor_id=anchor and p.day_index=p_day and p.voided_at is null and not private.work_plan_blocks_assignment(p.plan_text))
      or exists(select 1 from private.work_week_all_assignments x where x.week_id=w.id and x.day_index=p_day and x.voided_at is null and (x.advisor_id=anchor or (x.employee_id=anchor and x.state='solo')))) then
    raise exception 'Este asesor tiene su propia salida pendiente o asignada. Resuelve primero su ruta.';
   end if;
  end if;
  if not exists(select 1 from public.work_week_members r where r.week_id=w.id and r.staff_kind='advisor' and coalesce(r.team_lead_id,r.employee_id)=p_advisor
   and not exists(select 1 from public.work_week_advisor_support x where x.week_id=w.id and x.day_index=p_day and x.employee_id=r.employee_id and x.voided_at is null)) then raise exception 'Este asesor o ruta está apoyando a otro equipo. No puede recibir asistentes.';end if;
  select * into target from public.work_week_members where week_id=w.id and employee_id=p_advisor and staff_kind='advisor';
  select * into target_decision from public.work_week_assignments where week_id=w.id and day_index=p_day and employee_id=p_advisor and voided_at is null;
 end if;
 if p_state='solo' and not exists(select 1 from public.work_week_members r where r.week_id=w.id and r.staff_kind='advisor' and coalesce(r.team_lead_id,r.employee_id)=anchor
   and not exists(select 1 from public.work_week_advisor_support x where x.week_id=w.id and x.day_index=p_day and x.employee_id=r.employee_id and x.voided_at is null)) then raise exception 'Este asesor o ruta está apoyando a otro equipo.';end if;
 if (prev.id is not null or target_decision.id is not null or support) and p_confirm is distinct from true then
  raise exception 'Confirma la reasignación o modificación con un motivo.';
 end if;
 if prev.advisor_id is not null then select coalesce(route_name,employee_name) into previous_advisor from public.work_week_members where week_id=w.id and employee_id=prev.advisor_id;end if;
 context:=left(who.employee_name||case when support then ' (asesor como apoyo)' else '' end||' · '||to_char(w.starts_on+p_day,'DD/MM/YYYY')||' · '||coalesce(previous_advisor,prev.state,'pendiente')||' → '||coalesce(target.route_name,target.employee_name,p_state),240);
 why:=case when prev.id is not null or target_decision.id is not null or support then private.clean_reason(p_reason) else coalesce(nullif(btrim(p_reason),''),'Registro de planificación') end;
 perform set_config('ja.audit_reason',left(context||' · '||why,500),true);
 if prev.id is not null then
  if support then update public.work_week_advisor_support set voided_at=now(),voided_by=(select auth.uid()) where id=prev.id;
  else update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where id=prev.id;end if;
 end if;
 if target_decision.id is not null then update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where id=target_decision.id;end if;
 if p_state<>'pending' then
  if support then
   insert into public.work_week_advisor_support(week_id,day_index,employee_id,state,advisor_id,created_by) values(w.id,p_day,p_employee,p_state,p_advisor,(select auth.uid()));
  else
   insert into public.work_week_assignments(week_id,day_index,employee_id,state,advisor_id,created_by) values(w.id,p_day,p_employee,p_state,p_advisor,(select auth.uid()));
  end if;
 end if;
 update public.work_weeks set revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(w.id);
end;$$;
create or replace function private.save_work_week_plans(p_week bigint,p_revision integer,p_advisor bigint,p_changes jsonb,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; m public.work_week_members%rowtype; c jsonb; old public.work_week_plans%rowtype;
 anchor bigint; d integer; val text; why text; changed boolean:=false; actor uuid:=(select auth.uid());
begin
 if actor is null or coalesce(private.staff_role(),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if jsonb_typeof(p_changes) is distinct from 'array' or jsonb_array_length(p_changes) not between 1 and 7 then raise exception 'Selecciona de uno a siete días';end if;
 if exists(select 1 from jsonb_array_elements(p_changes) x where jsonb_typeof(x) is distinct from 'object' or jsonb_typeof(x->'day_index') is distinct from 'number' or not (x ? 'plan_text') or jsonb_typeof(x->'plan_text') not in ('string','null')) then raise exception 'Formato de plan inválido';end if;
 if (select count(distinct x->>'day_index') from jsonb_array_elements(p_changes) x)<>jsonb_array_length(p_changes) then raise exception 'Hay días repetidos';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or p_revision is distinct from w.revision then raise exception 'Actualiza la plantilla antes de guardar' using errcode='40001';end if;
 select * into m from public.work_week_members where week_id=w.id and employee_id=p_advisor and staff_kind='advisor';
 if not found then raise exception 'El asesor no pertenece a la plantilla';end if;
 anchor:=coalesce(m.team_lead_id,m.employee_id);
 for c in select value from jsonb_array_elements(p_changes) loop
  d:=(c->>'day_index')::integer;
  if d<0 or d>=w.day_count then raise exception 'Día fuera de la plantilla';end if;
  val:=nullif(upper(btrim(c->>'plan_text')),'');
  if val is not null and length(val)>2000 then raise exception 'Texto demasiado largo (máximo 2,000 caracteres por día)';end if;
  if private.work_plan_blocks_assignment(val) and exists(
    select 1 from private.work_week_all_assignments a where a.week_id=w.id and a.day_index=d and a.advisor_id=anchor and a.state='assigned' and a.voided_at is null
  ) then raise exception 'El día % ya tiene asistentes asignados. Retíralos o reasígnalos antes de guardar un plan sin salida.',to_char(w.starts_on+d,'DD/MM/YYYY');end if;
  if val is not null and exists(select 1 from public.work_week_members r join public.work_week_advisor_support x on x.week_id=r.week_id and x.employee_id=r.employee_id and x.day_index=d and x.voided_at is null where r.week_id=w.id and r.staff_kind='advisor' and coalesce(r.team_lead_id,r.employee_id)=anchor) and (
     (private.work_plan_blocks_assignment(val) and val~'(PERMISO|VACACIONES|DESCANSO)') or
     (not private.work_plan_blocks_assignment(val) and not exists(select 1 from public.work_week_members r where r.week_id=w.id and r.staff_kind='advisor' and coalesce(r.team_lead_id,r.employee_id)=anchor and not exists(select 1 from public.work_week_advisor_support x where x.week_id=w.id and x.day_index=d and x.employee_id=r.employee_id and x.voided_at is null)))
  ) then raise exception 'El día % tiene asesores apoyando a otra ruta. Revisa esas asignaciones antes de cambiar el plan.',to_char(w.starts_on+d,'DD/MM/YYYY');end if;
  select * into old from public.work_week_plans where week_id=w.id and advisor_id=anchor and day_index=d and voided_at is null;
  if found then
   if old.plan_text is not distinct from val then continue;end if;
   if val is null then
    if not private.can_change('weekly_work','void') then raise exception 'Sin permiso para anular el plan' using errcode='42501';end if;
    why:=private.clean_reason(p_reason);perform set_config('ja.audit_reason',why,true);
    update public.work_week_plans set voided_at=now(),voided_by=actor where id=old.id;
   else
    if not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para modificar el plan' using errcode='42501';end if;
    why:=private.clean_reason(p_reason);perform set_config('ja.audit_reason',why,true);
    update public.work_week_plans set plan_text=val,updated_at=now() where id=old.id;
   end if;
   changed:=true;
  elsif val is not null then
   if not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para agregar el plan' using errcode='42501';end if;
   perform set_config('ja.audit_reason','Alta del plan de trabajo semanal',true);
   insert into public.work_week_plans(week_id,advisor_id,day_index,plan_text,created_by) values(w.id,anchor,d,val,actor);
   changed:=true;
  end if;
 end loop;
 if changed then update public.work_weeks set revision=revision+1 where id=w.id;end if;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(w.id);
end;$$;

create or replace function private.refresh_work_week_routes(p_week bigint,p_revision integer,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso' using errcode='42501';end if;
 why:=private.clean_reason(p_reason);
 perform pg_advisory_xact_lock(561692);
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or p_revision is distinct from w.revision then raise exception 'Actualiza la plantilla';end if;
 if exists(select 1 from private.work_week_all_assignments where week_id=w.id and voided_at is null) or exists(select 1 from public.work_week_plans where week_id=w.id and voided_at is null) then raise exception 'La semana ya tiene registros. Conserva sus rutas históricas o anula primero sus asignaciones.';end if;
 perform set_config('ja.audit_reason',why,true);
 perform private.snapshot_work_routes(w.id);
 update public.work_weeks set revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);return private.work_week_snapshot(w.id);
end;$$;

create or replace function private.void_work_week(p_week bigint,p_revision integer,p_reason text) returns boolean
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','void') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or w.revision is distinct from p_revision then raise exception 'Actualiza la plantilla antes de anularla';end if;
 why:=private.clean_reason(p_reason);
 perform set_config('ja.audit_reason',why,true);
 update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where week_id=w.id and voided_at is null;
 update public.work_week_advisor_support set voided_at=now(),voided_by=(select auth.uid()) where week_id=w.id and voided_at is null;
 update public.work_week_plans set voided_at=now(),voided_by=(select auth.uid()) where week_id=w.id and voided_at is null;
 update public.work_weeks set voided_at=now(),voided_by=(select auth.uid()),revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return true;
end;$$;;
