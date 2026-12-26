-- Weekly field-work planning, independent of actual attendance/payroll.
-- Persist the weekly staff roster and only non-pending decisions.
alter table public.staff_permissions drop constraint staff_permissions_module_check;
alter table public.staff_permissions add constraint staff_permissions_module_check
 check(module in ('employees','departments','attendance','loans','vacations','bonuses','payroll','documents','weekly_work'));
-- Accept older clients (8 modules) without overwriting the new module's permission.
create or replace function private.save_permissions(p_user uuid,p_permissions jsonb,p_reason text) returns void
language plpgsql security definer set search_path='' as $$
declare x jsonb; m text; why text; n int;
begin
 if (select private.staff_role()) is distinct from 'admin' then raise exception 'Solo administrador';end if;
 if not exists(select 1 from public.staff_accounts where id=p_user and role='hr') then raise exception 'Selecciona una cuenta de Recursos Humanos';end if;
 why:=private.clean_reason(p_reason);
 if jsonb_typeof(p_permissions) is distinct from 'array' then raise exception 'Permisos incompletos';end if;
 n:=jsonb_array_length(p_permissions);
 if n not in (8,9) then raise exception 'Permisos incompletos';end if;
 if (select count(distinct v->>'module') from jsonb_array_elements(p_permissions) v)<>n then raise exception 'Módulos duplicados';end if;
 perform set_config('ja.audit_reason',why,true);
 for x in select value from jsonb_array_elements(p_permissions) loop
  m:=x->>'module';
  if m not in ('employees','departments','attendance','loans','vacations','bonuses','payroll','documents','weekly_work') or jsonb_typeof(x->'can_edit') is distinct from 'boolean' or jsonb_typeof(x->'can_delete') is distinct from 'boolean' then raise exception 'Permisos inválidos';end if;
  insert into public.staff_permissions as sp(staff_id,module,can_edit,can_delete) values(p_user,m,(x->>'can_edit')::boolean,(x->>'can_delete')::boolean)
  on conflict(staff_id,module) do update set can_edit=excluded.can_edit,can_delete=excluded.can_delete
  where (sp.can_edit,sp.can_delete) is distinct from (excluded.can_edit,excluded.can_delete);
 end loop;
 perform set_config('ja.audit_reason','',true);
end;$$;

create table public.work_weeks (
 id bigint generated always as identity primary key,
 starts_on date not null check(extract(isodow from starts_on)=1),
 day_count smallint not null check(day_count between 5 and 7),
 completion_rule text not null check(completion_rule in ('full_staff','advisors','teams')),
 revision integer not null default 0 check(revision>=0),
 created_by uuid not null,
 created_at timestamptz not null default now(),
 voided_at timestamptz,
 voided_by uuid
);
create unique index work_weeks_active_uidx on public.work_weeks(starts_on) where voided_at is null;
create table public.work_week_members (
 week_id bigint not null references public.work_weeks(id),
 employee_id bigint not null references public.employees(id),
 staff_kind text not null check(staff_kind in ('advisor','assistant')),
 employee_code text not null,
 employee_name text not null,
 primary key(week_id,employee_id)
);
create index work_week_members_employee_idx on public.work_week_members(employee_id);
create table public.work_week_assignments (
 id bigint generated always as identity primary key,
 week_id bigint not null,
 day_index smallint not null check(day_index between 0 and 6),
 employee_id bigint not null,
 state text not null check(state in ('assigned','solo','no_outing','off','leave')),
 advisor_id bigint,
 created_by uuid not null,
 created_at timestamptz not null default now(),
 voided_at timestamptz,
 voided_by uuid,
 foreign key(week_id,employee_id) references public.work_week_members(week_id,employee_id),
 foreign key(week_id,advisor_id) references public.work_week_members(week_id,employee_id),
 check((state='assigned')=(advisor_id is not null)),
 check(advisor_id is distinct from employee_id)
);
-- One assistant/decision per day enforced even under concurrent clients.
create unique index work_week_assignment_active_uidx on public.work_week_assignments(week_id,day_index,employee_id) where voided_at is null;
create index work_week_assignment_member_idx on public.work_week_assignments(week_id,employee_id);
create index work_week_assignment_advisor_idx on public.work_week_assignments(week_id,advisor_id) where advisor_id is not null;
alter table public.work_weeks enable row level security;
alter table public.work_week_members enable row level security;
alter table public.work_week_assignments enable row level security;
revoke all on public.work_weeks,public.work_week_members,public.work_week_assignments from public,anon,authenticated;
-- Only narrowly-scoped RPCs expose roster and decisions. No direct table access.
create trigger record_audit after insert or update of day_count,voided_at on public.work_weeks for each row execute function private.audit_operation();
create trigger record_audit after insert or update of voided_at on public.work_week_assignments for each row execute function private.audit_operation();

create function private.work_live_members() returns table(employee_id bigint,staff_kind text,employee_code text,employee_name text)
language sql stable security definer set search_path='' as $$
 select e.id,case when upper(btrim(e.job_title)) in ('ASESOR','ASESORA') then 'advisor' else 'assistant' end,e.employee_code,concat_ws(' ',e.first_name,e.last_name)
 from public.employees e
 where e.voided_at is null and e.status='active' and upper(btrim(e.job_title)) in ('ASESOR','ASESORA','ASISTENTE')
 order by e.first_name,e.last_name,e.id
$$;
revoke all on function private.work_live_members() from public,anon,authenticated;

-- Authoritative completion metrics shared by the interactive panel and export.
create function private.work_week_days(p_week bigint) returns table(day_index integer,work_date date,advisor_total integer,advisor_ready integer,assistant_total integer,assistant_ready integer,assigned integer,teams integer,complete boolean)
language sql stable security definer set search_path='' as $$
 with w as (select * from public.work_weeks where id=p_week and voided_at is null),
 roster as (select * from public.work_week_members where week_id=p_week),
 times as (select w.starts_on+i as dt,i,w.completion_rule from w cross join lateral generate_series(0,(w.day_count-1)::integer) i),
 counts as (
 select t.i,t.dt,t.completion_rule,
  (select count(*)::int from roster r where r.staff_kind='advisor') as a_total,
  (select count(*)::int from roster r where r.staff_kind='assistant') as s_total,
  (select count(*)::int from roster r where r.staff_kind='advisor' and exists (
    select 1 from public.work_week_assignments x where x.week_id=p_week and x.day_index=t.i and x.voided_at is null and (x.advisor_id=r.employee_id or (x.employee_id=r.employee_id and x.state in ('solo','no_outing'))))) as a_ready,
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
revoke all on function private.work_week_days(bigint) from public,anon,authenticated;

create function private.work_week_snapshot(p_week bigint) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare w public.work_weeks%rowtype; days jsonb; ready boolean;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null;
 if not found then raise exception 'La plantilla no existe o fue anulada';end if;
 select coalesce(jsonb_agg(to_jsonb(d) order by d.day_index),'[]'::jsonb),coalesce(bool_and(d.complete),false) into days,ready from private.work_week_days(w.id) d;
 return jsonb_build_object('week',jsonb_build_object('id',w.id,'starts_on',w.starts_on,'day_count',w.day_count,'completion_rule',w.completion_rule,'revision',w.revision),
 'members',coalesce((select jsonb_agg(jsonb_build_object('employee_id',m.employee_id,'staff_kind',m.staff_kind,'employee_code',m.employee_code,'employee_name',m.employee_name) order by m.staff_kind,m.employee_name,m.employee_id) from public.work_week_members m where m.week_id=w.id),'[]'::jsonb),
 'assignments',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'day_index',a.day_index,'employee_id',a.employee_id,'state',a.state,'advisor_id',a.advisor_id) order by a.day_index,a.employee_id) from public.work_week_assignments a where a.week_id=w.id and a.voided_at is null),'[]'::jsonb),
 'days',days,'can_export',ready);
end;$$;
revoke all on function private.work_week_snapshot(bigint) from public,anon,authenticated;

create function private.get_work_week(p_start date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_start is null or extract(isodow from p_start)<>1 then raise exception 'Escoge el lunes de la semana';end if;
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if i is not null then return private.work_week_snapshot(i);end if;
 return jsonb_build_object('week',null,'members',coalesce((select jsonb_agg(to_jsonb(m) order by m.staff_kind,m.employee_name) from private.work_live_members() m),'[]'::jsonb),'assignments','[]'::jsonb,'days','[]'::jsonb,'can_export',false);
end;$$;
create function public.get_work_week(p_start date) returns jsonb language sql stable security invoker set search_path='' as $$select private.get_work_week(p_start)$$;

create function private.create_work_week(p_start date,p_days integer,p_rule text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para crear plantillas' using errcode='42501';end if;
 if p_start is null or extract(isodow from p_start)<>1 or p_days not between 5 and 7 or p_rule not in ('full_staff','advisors','teams') then raise exception 'Semana o regla inválida';end if;
 perform pg_advisory_xact_lock(561691,(p_start-date '2000-01-03')::int);
 select id into i from public.work_weeks where starts_on=p_start and voided_at is null;
 if found then return private.work_week_snapshot(i);end if;
 perform set_config('ja.audit_reason','Creación de plantilla semanal con el personal activo',true);
 insert into public.work_weeks(starts_on,day_count,completion_rule,created_by) values(p_start,p_days,p_rule,(select auth.uid())) returning id into i;
 insert into public.work_week_members(week_id,employee_id,staff_kind,employee_code,employee_name)
 select i,m.employee_id,m.staff_kind,m.employee_code,m.employee_name from private.work_live_members() m;
 if not exists(select 1 from public.work_week_members where week_id=i and staff_kind='advisor') or not exists(select 1 from public.work_week_members where week_id=i and staff_kind='assistant') then
  raise exception 'Se necesita al menos un asesor y un asistente activos';
 end if;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(i);
end;$$;
create function public.create_work_week(p_start date,p_days integer,p_rule text) returns jsonb language sql security invoker set search_path='' as $$select private.create_work_week(p_start,p_days,p_rule)$$;

-- Atomic assignment, transfer, status change, or logical cancellation. Every
-- modification/transfer/void requires a reason and revision match.
create function private.change_work_assignment(p_week bigint,p_revision integer,p_day integer,p_employee bigint,p_state text,p_advisor bigint,p_reason text,p_confirm boolean) returns jsonb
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
 if prev.advisor_id is not null then select employee_name into previous_advisor from public.work_week_members where week_id=w.id and employee_id=prev.advisor_id;end if;
 context:=left(who.employee_name||' · '||to_char(w.starts_on+p_day,'DD/MM/YYYY')||' · '||coalesce(previous_advisor,prev.state,'pendiente')||' → '||coalesce(target.employee_name,p_state),240);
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
create function public.change_work_assignment(p_week bigint,p_revision integer,p_day integer,p_employee bigint,p_state text,p_advisor bigint,p_reason text,p_confirm boolean) returns jsonb
language sql security invoker set search_path='' as $$select private.change_work_assignment(p_week,p_revision,p_day,p_employee,p_state,p_advisor,p_reason,p_confirm)$$;

-- Calendar changes can add/drop only the unused tail days.
create function private.change_work_week_days(p_week bigint,p_revision integer,p_days integer,p_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_days not between 5 and 7 then raise exception 'Número de días inválido';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or w.revision is distinct from p_revision then raise exception 'Actualiza la plantilla antes de cambiarla';end if;
 why:=private.clean_reason(p_reason);
 if exists(select 1 from public.work_week_assignments where week_id=w.id and voided_at is null and day_index>=p_days) then raise exception 'Desasigna primero todos los registros de los días que vas a quitar.';end if;
 perform set_config('ja.audit_reason',why,true);
 update public.work_weeks set day_count=p_days,revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return private.work_week_snapshot(w.id);
end;$$;
create function public.change_work_week_days(p_week bigint,p_revision integer,p_days integer,p_reason text) returns jsonb language sql security invoker set search_path='' as $$select private.change_work_week_days(p_week,p_revision,p_days,p_reason)$$;

create function private.void_work_week(p_week bigint,p_revision integer,p_reason text) returns boolean
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; why text;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','void') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for update;
 if not found or w.revision is distinct from p_revision then raise exception 'Actualiza la plantilla antes de anularla';end if;
 why:=private.clean_reason(p_reason);
 perform set_config('ja.audit_reason',why,true);
 update public.work_week_assignments set voided_at=now(),voided_by=(select auth.uid()) where week_id=w.id and voided_at is null;
 update public.work_weeks set voided_at=now(),voided_by=(select auth.uid()),revision=revision+1 where id=w.id;
 perform set_config('ja.audit_reason','',true);
 return true;
end;$$;
create function public.void_work_week(p_week bigint,p_revision integer,p_reason text) returns boolean language sql security invoker set search_path='' as $$select private.void_work_week(p_week,p_revision,p_reason)$$;

create function private.export_work_week(p_week bigint,p_revision integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare w public.work_weeks%rowtype; result jsonb;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into w from public.work_weeks where id=p_week and voided_at is null for share;
 if not found or w.revision is distinct from p_revision then raise exception 'Actualiza la plantilla antes de exportar';end if;
 result:=private.work_week_snapshot(w.id);
 if (result->>'can_export')::boolean is not true then raise exception 'Completa todos los días requeridos antes de exportar.';end if;
 return result;
end;$$;
create function public.export_work_week(p_week bigint,p_revision integer) returns jsonb language sql security invoker set search_path='' as $$select private.export_work_week(p_week,p_revision)$$;

-- Public invoker wrappers call private, permission-checked implementations.
revoke all on function private.get_work_week(date),public.get_work_week(date),private.create_work_week(date,integer,text),public.create_work_week(date,integer,text),
 private.change_work_assignment(bigint,integer,integer,bigint,text,bigint,text,boolean),public.change_work_assignment(bigint,integer,integer,bigint,text,bigint,text,boolean),
 private.change_work_week_days(bigint,integer,integer,text),public.change_work_week_days(bigint,integer,integer,text),
 private.void_work_week(bigint,integer,text),public.void_work_week(bigint,integer,text),private.export_work_week(bigint,integer),public.export_work_week(bigint,integer) from public,anon,authenticated;
grant execute on function private.get_work_week(date),public.get_work_week(date),private.create_work_week(date,integer,text),public.create_work_week(date,integer,text),
 private.change_work_assignment(bigint,integer,integer,bigint,text,bigint,text,boolean),public.change_work_assignment(bigint,integer,integer,bigint,text,bigint,text,boolean),
 private.change_work_week_days(bigint,integer,integer,text),public.change_work_week_days(bigint,integer,integer,text),
 private.void_work_week(bigint,integer,text),public.void_work_week(bigint,integer,text),private.export_work_week(bigint,integer),public.export_work_week(bigint,integer) to authenticated;
