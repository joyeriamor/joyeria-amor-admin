-- Permanent shared routes. Weeks hold an immutable snapshot of the grouping.
create table public.work_routes (
 id bigint generated always as identity primary key,
 name text not null check(length(btrim(name)) between 2 and 100),
 created_by uuid,
 created_at timestamptz not null default now(),
 voided_at timestamptz,
 voided_by uuid
);
create unique index work_routes_name_active_uidx on public.work_routes(lower(btrim(name))) where voided_at is null;
create table public.work_route_members (
 id bigint generated always as identity primary key,
 route_id bigint not null references public.work_routes(id),
 employee_id bigint not null references public.employees(id),
 created_by uuid,
 created_at timestamptz not null default now(),
 voided_at timestamptz,
 voided_by uuid
);
create unique index work_route_member_active_uidx on public.work_route_members(employee_id) where voided_at is null;
create index work_route_member_route_idx on public.work_route_members(route_id);
create index work_route_member_employee_idx on public.work_route_members(employee_id);
alter table public.work_routes enable row level security;
alter table public.work_route_members enable row level security;
revoke all on public.work_routes,public.work_route_members from public,anon,authenticated;
create trigger record_audit after insert or update on public.work_routes for each row execute function private.audit_operation();
create trigger record_audit after insert or update on public.work_route_members for each row execute function private.audit_operation();

alter table public.work_week_members add column route_id bigint references public.work_routes(id),
 add column route_name text,
 add column team_lead_id bigint,
 add constraint work_week_members_team_fk foreign key(week_id,team_lead_id) references public.work_week_members(week_id,employee_id),
 add constraint work_week_members_route_pair_check check((route_id is null and route_name is null and team_lead_id is null) or (route_id is not null and route_name is not null and team_lead_id is not null and staff_kind='advisor'));
create index work_week_member_route_idx on public.work_week_members(route_id) where route_id is not null;
create index work_week_member_team_idx on public.work_week_members(week_id,team_lead_id) where team_lead_id is not null;
create trigger record_routes_audit after update of route_id,route_name,team_lead_id on public.work_week_members
 for each row execute function private.audit_operation();

create function private.work_live_members_with_routes()
returns table(employee_id bigint,staff_kind text,employee_code text,employee_name text,route_id bigint,route_name text,team_lead_id bigint)
language sql stable security definer set search_path='' as $$
 with base as materialized (select * from private.work_live_members()),
 active_routes as (
  select rm.employee_id,r.id as rid,r.name,
   count(*) over(partition by r.id) as n,min(rm.employee_id) over(partition by r.id) as lead
  from public.work_route_members rm join public.work_routes r on r.id=rm.route_id and r.voided_at is null
  join base b on b.employee_id=rm.employee_id and b.staff_kind='advisor'
  where rm.voided_at is null
 )
 select b.employee_id,b.staff_kind,b.employee_code,b.employee_name,ar.rid,ar.name,ar.lead
 from base b left join active_routes ar on ar.employee_id=b.employee_id and ar.n>=2
 order by b.staff_kind,b.employee_name,b.employee_id
$$;
revoke all on function private.work_live_members_with_routes() from public,anon,authenticated;

create function private.snapshot_work_routes(p_week bigint) returns void
language plpgsql security definer set search_path='' as $$
begin
 -- Join using the actual personnel already captured in this particular week.
 with group_members as (
  select m.employee_id,r.id as rid,r.name,
   count(*) over(partition by r.id) as n,min(m.employee_id) over(partition by r.id) as lead
  from public.work_week_members m join public.work_route_members rm on rm.employee_id=m.employee_id and rm.voided_at is null
  join public.work_routes r on r.id=rm.route_id and r.voided_at is null
  where m.week_id=p_week and m.staff_kind='advisor'
 ), desired as (
  select m.employee_id,g.rid,g.name,g.lead
  from public.work_week_members m left join group_members g on g.employee_id=m.employee_id and g.n>=2
  where m.week_id=p_week and m.staff_kind='advisor'
 )
 update public.work_week_members m set (route_id,route_name,team_lead_id)=(d.rid,d.name,d.lead)
 from desired d where m.week_id=p_week and m.employee_id=d.employee_id
   and (m.route_id,m.route_name,m.team_lead_id) is distinct from (d.rid,d.name,d.lead);
end;$$;
revoke all on function private.snapshot_work_routes(bigint) from public,anon,authenticated;

create function private.get_work_routes() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 return jsonb_build_object(
 'advisors',coalesce((select jsonb_agg(to_jsonb(m) order by m.employee_name) from private.work_live_members() m where m.staff_kind='advisor'),'[]'::jsonb),
 'routes',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'members',coalesce(
   (select jsonb_agg(jsonb_build_object('employee_id',e.id,'employee_code',e.employee_code,'employee_name',concat_ws(' ',e.first_name,e.last_name),'active',e.voided_at is null and e.status='active' and upper(btrim(e.job_title)) in ('ASESOR','ASESORA')) order by e.first_name,e.last_name,e.id)
    from public.work_route_members x join public.employees e on e.id=x.employee_id where x.route_id=r.id and x.voided_at is null),'[]'::jsonb)) order by r.name,r.id)
  from public.work_routes r where r.voided_at is null),'[]'::jsonb));
end;$$;
create function public.get_work_routes() returns jsonb language sql stable security invoker set search_path='' as $$select private.get_work_routes()$$;

create function private.save_work_route(p_id bigint,p_name text,p_members bigint[],p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare rid bigint; nm text; why text; conflict text; n integer;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para configurar rutas' using errcode='42501';end if;
 nm:=btrim(p_name);
 if nm is null or length(nm) not between 2 and 100 then raise exception 'Escribe un nombre de ruta de 2 a 100 caracteres';end if;
 n:=coalesce(cardinality(p_members),0);
 if n<2 or n>100 or (select count(distinct x) from unnest(p_members) x)<>n then raise exception 'Selecciona dos o más asesores diferentes';end if;
 why:=private.clean_reason(p_reason);
 perform pg_advisory_xact_lock(561692);
 if (select count(*) from private.work_live_members() m where m.staff_kind='advisor' and m.employee_id=any(p_members))<>n then raise exception 'Selecciona asesores activos del listado';end if;
 select concat_ws(' ',e.first_name,e.last_name)||' ya pertenece a '||r.name into conflict
 from public.work_route_members m join public.work_routes r on r.id=m.route_id and r.voided_at is null join public.employees e on e.id=m.employee_id
 where m.employee_id=any(p_members) and m.voided_at is null and m.route_id is distinct from p_id limit 1;
 if conflict is not null then raise exception '%; modifica primero esa agrupación.',conflict;end if;
 perform set_config('ja.audit_reason',why,true);
 if p_id is null then
  insert into public.work_routes(name,created_by) values(nm,(select auth.uid())) returning id into rid;
 else
  update public.work_routes set name=nm where id=p_id and voided_at is null returning id into rid;
  if rid is null then raise exception 'La ruta ya no existe';end if;
 end if;
 update public.work_route_members set voided_at=now(),voided_by=(select auth.uid()) where route_id=rid and voided_at is null and not(employee_id=any(p_members));
 insert into public.work_route_members(route_id,employee_id,created_by)
 select rid,x,(select auth.uid()) from unnest(p_members) x where not exists(select 1 from public.work_route_members m where m.route_id=rid and m.employee_id=x and m.voided_at is null);
 perform set_config('ja.audit_reason','',true);
 return private.get_work_routes();
end;$$;
create function public.save_work_route(p_id bigint,p_name text,p_members bigint[],p_reason text) returns jsonb language sql security invoker set search_path='' as $$select private.save_work_route(p_id,p_name,p_members,p_reason)$$;

create function private.void_work_route(p_id bigint,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','void') then raise exception 'Sin permiso' using errcode='42501';end if;
 why:=private.clean_reason(p_reason);perform pg_advisory_xact_lock(561692);
 perform set_config('ja.audit_reason',why,true);
 update public.work_routes set voided_at=now(),voided_by=(select auth.uid()) where id=p_id and voided_at is null;
 if not found then raise exception 'La ruta ya no existe';end if;
 update public.work_route_members set voided_at=now(),voided_by=(select auth.uid()) where route_id=p_id and voided_at is null;
 perform set_config('ja.audit_reason','',true);return private.get_work_routes();
end;$$;
create function public.void_work_route(p_id bigint,p_reason text) returns jsonb language sql security invoker set search_path='' as $$select private.void_work_route(p_id,p_reason)$$;

-- Allow refreshing an empty template; never reorganize already-recorded teams automatically.
create function private.refresh_work_week_routes(p_week bigint,p_revision integer,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso' using errcode='42501';end if;
 why:=private.clean_reason(p_reason);
 perform pg_advisory_xact_lock(561692);
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or p_revision is distinct from w.revision then raise exception 'Actualiza la plantilla';end if;
 if exists(select 1 from public.work_week_assignments where week_id=w.id and voided_at is null) then raise exception 'La semana ya tiene registros. Conserva sus rutas históricas o anula primero sus asignaciones.';end if;
 perform set_config('ja.audit_reason',why,true);
 perform private.snapshot_work_routes(w.id);
 update public.work_weeks set revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);return private.work_week_snapshot(w.id);
end;$$;
create function public.refresh_work_week_routes(p_week bigint,p_revision integer,p_reason text) returns jsonb language sql security invoker set search_path='' as $$select private.refresh_work_week_routes(p_week,p_revision,p_reason)$$;

revoke all on function private.get_work_routes(),public.get_work_routes(),private.save_work_route(bigint,text,bigint[],text),public.save_work_route(bigint,text,bigint[],text),private.void_work_route(bigint,text),public.void_work_route(bigint,text),private.refresh_work_week_routes(bigint,integer,text),public.refresh_work_week_routes(bigint,integer,text) from public,anon,authenticated;
grant execute on function private.get_work_routes(),public.get_work_routes(),private.save_work_route(bigint,text,bigint[],text),public.save_work_route(bigint,text,bigint[],text),private.void_work_route(bigint,text),public.void_work_route(bigint,text),private.refresh_work_week_routes(bigint,integer,text),public.refresh_work_week_routes(bigint,integer,text) to authenticated;

-- Initial grouping explicitly requested by the owner; no employee IDs hardcoded.
do $$
declare ids bigint[]; rid bigint;
begin
 select array_agg(employee_id order by employee_id) into ids from private.work_live_members()
 where staff_kind='advisor' and upper(employee_name) in ('CIELO ANGELICA VAZQUEZ PUIG','NAISEL GUADARRAMA POSADA');
 if cardinality(ids) is distinct from 2 then raise exception 'No se identificó inequívocamente a las dos asesoras de la ruta inicial';end if;
 perform set_config('ja.audit_reason','Configuración inicial solicitada: Cielo y Naisel comparten ruta',true);
 insert into public.work_routes(name) values('Cielo y Naisel') returning id into rid;
 insert into public.work_route_members(route_id,employee_id) select rid,x from unnest(ids) x;
 perform set_config('ja.audit_reason','',true);
end;$$;

-- Resolve coverage and assignment targets at the common team anchor.
create or replace function private.work_week_days(p_week bigint) returns table(day_index integer,work_date date,advisor_total integer,advisor_ready integer,assistant_total integer,assistant_ready integer,assigned integer,teams integer,complete boolean)
language sql stable security definer set search_path='' as $$
 with w as (select * from public.work_weeks where id=p_week and voided_at is null),
 roster as (select * from public.work_week_members where week_id=p_week),
 times as (select w.starts_on+i as dt,i,w.completion_rule from w cross join lateral generate_series(0,(w.day_count-1)::integer) i),
 counts as (
 select t.i,t.dt,t.completion_rule,
  (select count(*)::int from roster r where r.staff_kind='advisor') as a_total,
  (select count(*)::int from roster r where r.staff_kind='assistant') as s_total,
  (select count(*)::int from roster r where r.staff_kind='advisor' and exists (
    select 1 from public.work_week_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and (x.advisor_id=coalesce(r.team_lead_id,r.employee_id) or (x.employee_id=coalesce(r.team_lead_id,r.employee_id) and x.state in ('solo','no_outing'))))) as a_ready,
  (select count(*)::int from roster r where r.staff_kind='assistant' and exists (
    select 1 from public.work_week_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and x.employee_id=r.employee_id and x.state in ('assigned','off','leave'))) as s_ready,
  (select count(*)::int from public.work_week_assignments x where x.week_id=p_week and x.day_index=t.i and x.state='assigned' and x.voided_at is null) a_count,
  (select count(distinct x.advisor_id)::int from public.work_week_assignments x where x.week_id=p_week and x.day_index=t.i and x.state='assigned' and x.voided_at is null) t_count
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
 'assignments',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'day_index',a.day_index,'employee_id',a.employee_id,'state',a.state,'advisor_id',a.advisor_id) order by a.day_index,a.employee_id) from public.work_week_assignments a where a.week_id=w.id and a.voided_at is null),'[]'::jsonb),
 'days',days,'can_export',ready);
end;$$;

create or replace function private.get_work_week(p_start date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_start is null or extract(isodow from p_start)<>1 then raise exception 'Escoge el lunes de la semana';end if;
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if i is not null then return private.work_week_snapshot(i);end if;
 return jsonb_build_object('week',null,'members',coalesce((select jsonb_agg(to_jsonb(m) order by m.staff_kind,m.employee_name) from private.work_live_members_with_routes() m),'[]'::jsonb),'assignments','[]'::jsonb,'days','[]'::jsonb,'can_export',false);
end;$$;

create or replace function private.create_work_week(p_start date,p_days integer,p_rule text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para crear plantillas' using errcode='42501';end if;
 if p_start is null or extract(isodow from p_start)<>1 or p_days not between 5 and 7 or p_rule not in ('full_staff','advisors','teams') then raise exception 'Semana o regla inválida';end if;
 perform pg_advisory_xact_lock(561692);
 perform pg_advisory_xact_lock(561691,(p_start-date '2000-01-03')::int);
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if found then return private.work_week_snapshot(i);end if;
 perform set_config('ja.audit_reason','Creación de plantilla semanal con el personal activo',true);
 insert into public.work_weeks(starts_on,day_count,completion_rule,created_by) values(p_start,p_days,p_rule,(select auth.uid())) returning id into i;
 insert into public.work_week_members(week_id,employee_id,staff_kind,employee_code,employee_name)
 select i,m.employee_id,m.staff_kind,m.employee_code,m.employee_name from private.work_live_members() m;
 perform private.snapshot_work_routes(i);
 if not exists(select 1 from public.work_week_members where week_id=i and staff_kind='advisor') or not exists(select 1 from public.work_week_members where week_id=i and staff_kind='assistant') then
  raise exception 'Se necesita al menos un asesor y un asistente activos';
 end if;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(i);
end;$$;

create or replace function private.change_work_assignment(p_week bigint,p_revision integer,p_day integer,p_employee bigint,p_state text,p_advisor bigint,p_reason text,p_confirm boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; prev public.work_week_assignments%rowtype; target_decision public.work_week_assignments%rowtype; who public.work_week_members%rowtype; target public.work_week_members%rowtype; previous_advisor text; why text; context text;
begin
 if (select auth.uid()) is null then raise exception 'Sin sesión' using errcode='42501';end if;
 if not private.can_change('weekly_work',case when p_state='pending' then 'void' else 'edit' end) then raise exception 'Sin permiso para esta operación' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found then raise exception 'No existe la plantilla';end if;
 if p_revision is distinct from w.revision then raise exception 'La plantilla cambió en otro equipo. Actualiza y vuelve a intentarlo.' using errcode='40001';end if;
 if p_day is null or p_day<0 or p_day>=w.day_count then raise exception 'Día fuera de la semana';end if;
 select * into who from public.work_week_members where week_id=w.id and employee_id=p_employee;
 if not found then raise exception 'Empleado fuera de esta plantilla';end if;
 if who.staff_kind='advisor' and who.team_lead_id is not null and who.team_lead_id<>p_employee then
  p_employee:=who.team_lead_id;
  select * into who from public.work_week_members where week_id=w.id and employee_id=p_employee;
 end if;
 if p_state='assigned' and p_advisor is not null then
  select * into target from public.work_week_members where week_id=w.id and employee_id=p_advisor and staff_kind='advisor';
  if not found then raise exception 'Asesor fuera de esta plantilla';end if;
  p_advisor:=coalesce(target.team_lead_id,target.employee_id);
 end if;
 if p_state is null or (who.staff_kind='assistant' and p_state not in ('pending','assigned','off','leave')) or (who.staff_kind='advisor' and p_state not in ('pending','solo','no_outing')) then raise exception 'Estado no válido para el puesto';end if;
 if (p_state='assigned') is distinct from (p_advisor is not null) then raise exception 'Indica un asesor válido';end if;
 select * into prev from public.work_week_assignments where week_id=w.id and day_index=p_day and employee_id=p_employee and voided_at is null;
 if p_state='pending' and prev.id is null then return private.work_week_snapshot(w.id);end if;
 if prev.id is not null and (prev.state,prev.advisor_id) is not distinct from (p_state,p_advisor) then return private.work_week_snapshot(w.id);end if;
 if who.staff_kind='advisor' and p_state in ('solo','no_outing') and exists(select 1 from public.work_week_assignments a where a.week_id=w.id and a.day_index=p_day and a.advisor_id=p_employee and a.voided_at is null) then
  raise exception 'Primero desasigna o mueve los asistentes de este asesor.';
 end if;
 if p_state='assigned' then
  select * into target from public.work_week_members where week_id=w.id and employee_id=p_advisor and staff_kind='advisor';
  if not found then raise exception 'Asesor fuera de esta plantilla';end if;
  select * into target_decision from public.work_week_assignments where week_id=w.id and day_index=p_day and employee_id=p_advisor and voided_at is null;
 end if;
 if (prev.id is not null or target_decision.id is not null) and p_confirm is distinct from true then
  raise exception 'Confirma la reasignación o modificación con un motivo.';
 end if;
 if prev.advisor_id is not null then select coalesce(route_name,employee_name) into previous_advisor from public.work_week_members where week_id=w.id and employee_id=prev.advisor_id;end if;
 context:=left(coalesce(who.route_name,who.employee_name)||' · '||to_char(w.starts_on+p_day,'DD/MM/YYYY')||' · '||coalesce(previous_advisor,prev.state,'pendiente')||' → '||coalesce(target.route_name,target.employee_name,p_state),240);
 why:=case when prev.id is not null or target_decision.id is not null then private.clean_reason(p_reason) else coalesce(nullif(btrim(p_reason),''),'Registro de planificación') end;
 perform set_config('ja.audit_reason',left(context||' · '||why,500),true);
 if prev.id is not null then update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where id=prev.id;end if;
 if target_decision.id is not null then update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where id=target_decision.id;end if;
 if p_state<>'pending' then
  insert into public.work_week_assignments(week_id,day_index,employee_id,state,advisor_id,created_by)
  values(w.id,p_day,p_employee,p_state,p_advisor,(select auth.uid()));
 end if;
 update public.work_weeks set revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(w.id);
end;$$;
