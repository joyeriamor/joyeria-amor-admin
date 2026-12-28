-- Sunday to Saturday work-planning calendar (does not change payroll or attendance).
lock table public.work_weeks, public.work_week_assignments in share row exclusive mode;
do $$ begin
 if exists(select 1 from public.work_weeks w join public.work_week_assignments a on a.week_id=w.id where w.voided_at is null and extract(dow from w.starts_on)<>0) then
  raise exception 'Existing assignments require a date-preserving migration';
 end if;
end $$;
alter table public.work_weeks drop constraint work_weeks_starts_on_check;
create or replace trigger record_audit after insert or update of starts_on,day_count,voided_at,completion_rule on public.work_weeks for each row execute function private.audit_operation();
select set_config('ja.audit_reason','Semana de trabajo solicitada: domingo a sábado, sin mover asignaciones existentes',true);
update public.work_weeks set starts_on=starts_on-((extract(dow from starts_on))::int),day_count=7,revision=revision+1 where voided_at is null and (extract(dow from starts_on)<>0 or day_count<>7);
select set_config('ja.audit_reason','',true);
alter table public.work_weeks add constraint work_weeks_sunday_active_check check(voided_at is not null or (extract(dow from starts_on)=0 and day_count=7));

create table public.work_week_plans(
 id bigint generated always as identity primary key,
 week_id bigint not null,
 advisor_id bigint not null,
 day_index smallint not null check(day_index between 0 and 6),
 plan_text text not null check(length(btrim(plan_text)) between 1 and 2000 and plan_text=upper(plan_text)),
 created_by uuid not null,
 created_at timestamptz not null default now(),
 updated_at timestamptz,
 voided_at timestamptz,
 voided_by uuid,
 foreign key(week_id,advisor_id) references public.work_week_members(week_id,employee_id)
);
create unique index work_week_plans_active_uidx on public.work_week_plans(week_id,advisor_id,day_index) where voided_at is null;
create index work_week_plans_member_idx on public.work_week_plans(week_id,advisor_id);
alter table public.work_week_plans enable row level security;
revoke all on public.work_week_plans from public,anon,authenticated;
create trigger record_audit after insert or update on public.work_week_plans for each row execute function private.audit_operation();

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
 'plans',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'day_index',p.day_index,'advisor_id',p.advisor_id,'plan_text',p.plan_text) order by p.advisor_id,p.day_index) from public.work_week_plans p where p.week_id=w.id and p.voided_at is null),'[]'::jsonb),'days',days,'can_export',ready);
end;$$;

create or replace function private.get_work_week(p_start date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_start is null or extract(dow from p_start)<>0 then raise exception 'Actualiza la página: la semana comienza el domingo';end if;
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if i is not null then return private.work_week_snapshot(i);end if;
 return jsonb_build_object('week',null,'members',coalesce((select jsonb_agg(to_jsonb(m) order by m.staff_kind,m.employee_name) from private.work_live_members_with_routes() m),'[]'::jsonb),'assignments','[]'::jsonb,'plans','[]'::jsonb,'days','[]'::jsonb,'can_export',false);
end;$$;

create or replace function private.create_work_week(p_start date,p_days integer,p_rule text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para crear plantillas' using errcode='42501';end if;
 if p_start is null or extract(dow from p_start)<>0 or p_days<>7 then raise exception 'La semana debe ser de domingo a sábado. Actualiza la página.';end if;
 perform pg_advisory_xact_lock(561692);
 perform pg_advisory_xact_lock(561691,(p_start-date '2000-01-03')::int);
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if found then return private.work_week_snapshot(i);end if;
 perform set_config('ja.audit_reason','Creación de plantilla semanal con el personal activo',true);
 insert into public.work_weeks(starts_on,day_count,completion_rule,created_by) values(p_start,p_days,'advisors',(select auth.uid())) returning id into i;
 insert into public.work_week_members(week_id,employee_id,staff_kind,employee_code,employee_name)
 select i,m.employee_id,m.staff_kind,m.employee_code,m.employee_name from private.work_live_members() m;
 perform private.snapshot_work_routes(i);
 if not exists(select 1 from public.work_week_members where week_id=i and staff_kind='advisor') or not exists(select 1 from public.work_week_members where week_id=i and staff_kind='assistant') then
  raise exception 'Se necesita al menos un asesor y un asistente activos';
 end if;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(i);
end;$$;


-- Changes are atomic and revision-checked. Pasting text never changes assistant assignments.
create function private.save_work_week_plans(p_week bigint,p_revision integer,p_advisor bigint,p_changes jsonb,p_reason text) returns jsonb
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
create function public.save_work_week_plans(p_week bigint,p_revision integer,p_advisor bigint,p_changes jsonb,p_reason text) returns jsonb
language sql security invoker set search_path='' as $$select private.save_work_week_plans(p_week,p_revision,p_advisor,p_changes,p_reason)$$;
revoke all on function private.save_work_week_plans(bigint,integer,bigint,jsonb,text),public.save_work_week_plans(bigint,integer,bigint,jsonb,text) from public,anon,authenticated;
grant execute on function private.save_work_week_plans(bigint,integer,bigint,jsonb,text),public.save_work_week_plans(bigint,integer,bigint,jsonb,text) to authenticated;
create or replace function private.refresh_work_week_routes(p_week bigint,p_revision integer,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso' using errcode='42501';end if;
 why:=private.clean_reason(p_reason);
 perform pg_advisory_xact_lock(561692);
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or p_revision is distinct from w.revision then raise exception 'Actualiza la plantilla';end if;
 if exists(select 1 from public.work_week_assignments where week_id=w.id and voided_at is null) or exists(select 1 from public.work_week_plans where week_id=w.id and voided_at is null) then raise exception 'La semana ya tiene registros. Conserva sus rutas históricas o anula primero sus asignaciones.';end if;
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
 update public.work_week_plans set voided_at=now(),voided_by=(select auth.uid()) where week_id=w.id and voided_at is null;
 update public.work_weeks set voided_at=now(),voided_by=(select auth.uid()),revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return true;
end;$$;
