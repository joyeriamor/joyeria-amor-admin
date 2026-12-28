-- Permanent weekly export rule: every advisor/route has a decision each day.
-- Preserve voided historical templates; old cached clients cannot choose a different rule.
alter table public.work_weeks alter column completion_rule set default 'advisors';
create or replace trigger record_audit after insert or update of day_count,voided_at,completion_rule on public.work_weeks for each row execute function private.audit_operation();

select set_config('ja.audit_reason','Regla fija solicitada: resolver todos los asesores por día; asistentes opcionales',true);
update public.work_weeks set completion_rule='advisors',revision=revision+1 where voided_at is null and completion_rule<>'advisors';
select set_config('ja.audit_reason','',true);

alter table public.work_weeks add constraint work_weeks_fixed_active_rule_check check(voided_at is not null or completion_rule='advisors');

create or replace function private.create_work_week(p_start date,p_days integer,p_rule text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare i bigint;
begin
 if (select auth.uid()) is null or not private.can_change('weekly_work','edit') then raise exception 'Sin permiso para crear plantillas' using errcode='42501';end if;
 if p_start is null or extract(isodow from p_start)<>1 or p_days not between 5 and 7 then raise exception 'Semana inválida';end if;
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

