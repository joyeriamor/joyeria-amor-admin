-- Approved additional earnings. Sunday belongs to the following Monday-Saturday.
-- Separate from base wages; one active Sunday item per person/date.
create table public.payroll_extras (
 id bigint generated always as identity primary key,
 employee_id bigint not null references public.employees(id),
 work_date date not null,
 week_start date generated always as (work_date-case when extract(isodow from work_date)=7 then -1 else extract(isodow from work_date)::integer-1 end) stored,
 kind text not null check(kind in ('sunday','holiday','overtime','bonus','commission','other')),
 hours numeric(5,2) check(hours>0 and hours<=24),
 amount numeric(12,2) not null check(amount>0),
 reason text not null check(length(btrim(reason)) between 3 and 500),
 created_by uuid not null,
 created_at timestamptz not null default now(),
 voided_at timestamptz,
 voided_by uuid,
 check(kind<>'sunday' or (extract(isodow from work_date)=7 and hours is not null)),
 check(kind not in ('holiday','overtime') or hours is not null)
);
create unique index payroll_sunday_active_uidx on public.payroll_extras(employee_id,work_date) where kind='sunday' and voided_at is null;
create index payroll_extras_week_employee_idx on public.payroll_extras(week_start,employee_id) where voided_at is null;
create index payroll_extras_employee_idx on public.payroll_extras(employee_id);
alter table public.payroll_extras enable row level security;
revoke all on public.payroll_extras from public,anon,authenticated;
grant select on public.payroll_extras to authenticated;
create policy payroll_extras_read on public.payroll_extras for select to authenticated
 using ((select private.staff_role()) in ('admin','hr') and voided_at is null);

alter table public.payroll_entries add column detailed_earnings numeric(12,2) not null default 0
 check(detailed_earnings>=0 and detailed_earnings<=other_earnings);
grant select(detailed_earnings) on public.payroll_entries to authenticated;

-- The period lock serializes extra approval with generation and closing.
create function private.guard_payroll_extra() returns trigger
language plpgsql security definer set search_path='' as $$
declare target_week date; p_state text; e public.employees%rowtype; op text;
begin
 op:=case when tg_op='UPDATE' and new.voided_at is not null then 'void' else 'edit' end;
 if (select auth.uid()) is null or not private.can_change('payroll',op) then raise exception 'Sin permiso para percepciones' using errcode='42501';end if;
 perform private.clean_reason(current_setting('ja.audit_reason',true));
 target_week:=new.work_date-case when extract(isodow from new.work_date)=7 then -1 else extract(isodow from new.work_date)::integer-1 end;
 if tg_op='UPDATE' and (old.employee_id,old.work_date) is distinct from (new.employee_id,new.work_date) then
  raise exception 'Anula y vuelve a registrar para corregir la fecha o el empleado.';
 end if;
 select status into p_state from public.payroll_periods where starts_on=target_week and frequency='weekly' and voided_at is null for update;
 if p_state='closed' then raise exception 'La nómina correspondiente ya está cerrada; reábrela con autorización antes de corregir.';end if;
 if new.voided_at is null then
  select * into e from public.employees where id=new.employee_id and voided_at is null;
  if not found or new.work_date<e.hire_date or (e.termination_date is not null and new.work_date>e.termination_date) then raise exception 'Fecha fuera de la relación laboral.';end if;
  if e.payment_frequency<>'weekly' and tg_op='INSERT' then raise exception 'Este registro automático está disponible para empleados de nómina semanal.';end if;
  if new.work_date>(now() at time zone 'America/Mexico_City')::date then raise exception 'Registra el extra una vez trabajado el día.';end if;
  if new.kind='sunday' and (extract(isodow from new.work_date)<>7 or new.hours is null) then raise exception 'Selecciona un domingo y las horas trabajadas.';end if;
  if new.kind in ('holiday','overtime') and new.hours is null then raise exception 'Registra las horas trabajadas.';end if;
 end if;
 return new;
end;$$;
revoke all on function private.guard_payroll_extra() from public,anon,authenticated;
create trigger guard_payroll_extra before insert or update on public.payroll_extras for each row execute function private.guard_payroll_extra();
create trigger record_audit after insert or update on public.payroll_extras for each row execute function private.audit_operation();

create function private.reconcile_payroll_extra() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_total numeric;
begin
 select coalesce(sum(amount),0) into v_total from public.payroll_extras
 where week_start=new.week_start and employee_id=new.employee_id and voided_at is null;
 update public.payroll_entries e set other_earnings=e.other_earnings-e.detailed_earnings+v_total,detailed_earnings=v_total
 from public.payroll_periods p where p.id=e.period_id and p.frequency='weekly' and p.starts_on=new.week_start
 and p.status='draft' and p.voided_at is null and e.employee_id=new.employee_id and e.voided_at is null
 and e.detailed_earnings is distinct from v_total;
 return new;
end;$$;
revoke all on function private.reconcile_payroll_extra() from public,anon,authenticated;
create trigger reconcile_payroll_extra after insert or update of amount,voided_at on public.payroll_extras for each row execute function private.reconcile_payroll_extra();

-- Insert applies previously approved extras even when no payroll existed at capture time.
-- Weekly manual edits must not overwrite or duplicate detailed totals.
create function private.guard_extra_entry() returns trigger
language plpgsql security definer set search_path='' as $$
declare f text; wk date; v_total numeric;
begin
 select frequency,starts_on into f,wk from public.payroll_periods where id=new.period_id;
 if f='weekly' then
  if tg_op='INSERT' then
   select coalesce(sum(amount),0) into v_total from public.payroll_extras
   where week_start=wk and employee_id=new.employee_id and voided_at is null;
   new.detailed_earnings:=v_total;new.other_earnings:=new.other_earnings+v_total;
  elsif new.other_earnings-new.detailed_earnings is distinct from old.other_earnings-old.detailed_earnings then
   raise exception 'Registra o modifica las percepciones desde el detalle de extras.';
  end if;
  if new.voided_at is not null and new.detailed_earnings>0 then raise exception 'Anula las percepciones vigentes antes de anular el movimiento.';end if;
 end if;
 return new;
end;$$;
revoke all on function private.guard_extra_entry() from public,anon,authenticated;
create trigger guard_extra_entry before insert or update on public.payroll_entries for each row execute function private.guard_extra_entry();

create function private.add_payroll_extra(p_employee_id bigint,p_work_date date,p_kind text,p_hours numeric,p_amount numeric,p_reason text,p_approved boolean) returns bigint
language plpgsql security definer set search_path='' as $$
declare why text; n bigint;
begin
 if (select auth.uid()) is null or not private.can_change('payroll','edit') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_approved is distinct from true then raise exception 'Confirma el importe autorizado y las prestaciones que correspondan.';end if;
 why:=private.clean_reason(p_reason);
 if p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) then raise exception 'Importe inválido';end if;
 perform set_config('ja.audit_reason',why,true);
 insert into public.payroll_extras(employee_id,work_date,kind,hours,amount,reason,created_by)
 values(p_employee_id,p_work_date,p_kind,p_hours,p_amount,why,(select auth.uid())) returning id into n;
 perform set_config('ja.audit_reason','',true);return n;
end;$$;
create function public.add_payroll_extra(p_employee_id bigint,p_work_date date,p_kind text,p_hours numeric,p_amount numeric,p_reason text,p_approved boolean) returns bigint
language sql security invoker set search_path='' as $$select private.add_payroll_extra(p_employee_id,p_work_date,p_kind,p_hours,p_amount,p_reason,p_approved)$$;
revoke all on function private.add_payroll_extra(bigint,date,text,numeric,numeric,text,boolean),public.add_payroll_extra(bigint,date,text,numeric,numeric,text,boolean) from public,anon;
grant execute on function private.add_payroll_extra(bigint,date,text,numeric,numeric,text,boolean),public.add_payroll_extra(bigint,date,text,numeric,numeric,text,boolean) to authenticated;

-- All corrections use the existing audited permission gate. Prevent orphaned extras.
do $$
declare f text:=pg_get_functiondef('private.change_record(text,text,text,jsonb,text)'::regprocedure);
 anchor text:=$x$when 'payroll_deductions' then m:='payroll';allowed:=array['concept','amount','reason'];$x$;
 employee_anchor text:=$x$select 1 from public.attendance where employee_id=p_id::bigint and voided_at is null union all$x$;
begin
 if strpos(f,anchor)=0 or strpos(f,employee_anchor)=0 then raise exception 'No coincide la función de bitácora';end if;
 f:=replace(f,anchor,anchor||$x$
 when 'payroll_extras' then m:='payroll';allowed:=array['kind','hours','amount','reason'];$x$);
 f:=replace(f,employee_anchor,employee_anchor||$x$
     select 1 from public.payroll_extras where employee_id=p_id::bigint and voided_at is null union all$x$);
 execute f;
end;$$;

-- Do not permit closing with any earned extra omitted, nor with a Sunday mark
-- on the preceding Sunday that lacks a matching approved entry. This also
-- protects against a stale preview or a voided weekly movement.
create function private.validate_extras_close() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if old.status='draft' and new.status='closed' and new.frequency='weekly' then
  if exists(
   select 1 from public.payroll_extras x
   left join public.payroll_entries e on e.period_id=new.id and e.employee_id=x.employee_id and e.voided_at is null
   where x.week_start=new.starts_on and x.voided_at is null
   group by x.employee_id,e.id,e.detailed_earnings
   having e.id is null or e.detailed_earnings<>sum(x.amount)
  ) then raise exception 'Hay percepciones adicionales sin incluir. Genera los movimientos correspondientes antes de cerrar.';end if;
  if exists(
   select 1 from public.attendance a join public.employees e on e.id=a.employee_id
   where a.work_date=new.starts_on-1 and a.kind in ('present','late') and a.voided_at is null
    and e.payment_frequency='weekly' and e.voided_at is null
    and not exists(select 1 from public.payroll_extras x where x.employee_id=a.employee_id and x.work_date=a.work_date and x.kind='sunday' and x.voided_at is null)
  ) then raise exception 'Hay asistencia del domingo anterior sin percepción autorizada. Registra su importe antes de cerrar.';end if;
 end if;
 return new;
end;$$;
revoke all on function private.validate_extras_close() from public,anon,authenticated;
create trigger validate_extras_close before update of status on public.payroll_periods for each row execute function private.validate_extras_close();

-- Sunday attendance is handled in the following pay period, never counted as a seventh base day.
create or replace function private.weekly_payroll_projection(p_period_id bigint)
returns table(employee_id bigint,employee_code text,employee_name text,daily_rate numeric,worked_days integer,absence_days integer,
 pending_days integer,missing_salary_days integer,paid_days numeric,rest_amount numeric,salary numeric,snapshot jsonb,
 existing_entry_id bigint,existing_source text,existing_reviewed boolean,excluded boolean)
language plpgsql stable security definer set search_path='' as $$
declare p public.payroll_periods%rowtype;
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 select * into p from public.payroll_periods where id=p_period_id and voided_at is null;
 if not found or p.frequency<>'weekly' or extract(isodow from p.starts_on)<>1 or p.ends_on-p.starts_on not in (5,6) then
  raise exception 'Selecciona una nómina semanal de lunes a sábado o domingo.';
 end if;
 return query
 with eligible as (
  select e.id,e.employee_code,concat_ws(' ',e.first_name,e.last_name) as name,e.hire_date,e.termination_date, (e.payment_frequency='weekly' and e.status in ('active','terminated')) as regular_eligible
  from public.employees e
  where e.voided_at is null and (
   (e.payment_frequency='weekly' and e.status in ('active','terminated')
   and e.hire_date<=p.starts_on+5 and (e.termination_date is null or e.termination_date>=p.starts_on))
   or exists(select 1 from public.payroll_extras x where x.week_start=p.starts_on and x.employee_id=e.id and x.voided_at is null)
  )
 ), work as (
  select e.id,dt.daydate, a.kind, a.notes, sh.daily_salary,
   case when a.kind='absence' then 0::numeric else 1::numeric end as factor,
   (a.kind is null or a.kind not in ('present','late','absence')) as pending
  from eligible e
  cross join lateral (select p.starts_on+i as daydate from generate_series(0,5) as i) dt
  left join public.attendance a on a.employee_id=e.id and a.work_date=dt.daydate and a.voided_at is null
  left join lateral (select s.daily_salary from public.salary_history s where s.employee_id=e.id and s.effective_date<=dt.daydate and s.voided_at is null
   order by s.effective_date desc,s.id desc limit 1) sh on true
  where e.regular_eligible and dt.daydate>=e.hire_date and (e.termination_date is null or dt.daydate<=e.termination_date)
 ), aggregate_work as (
  select w.id,
   count(*) filter(where w.kind in ('present','late'))::integer as present_count,
   count(*) filter(where w.kind='absence')::integer as absence_count,
   count(*) filter(where w.pending)::integer as pending_count,
   count(*) filter(where w.daily_salary is null)::integer as missing_count,
   sum(w.factor) as paid_workdays, sum(coalesce(w.daily_salary,0)*w.factor) as work_amount,
   jsonb_agg(jsonb_build_object('date',w.daydate,'kind',coalesce(w.kind,'missing'),'notes',w.notes,'rate',w.daily_salary,'factor',w.factor,'pending',w.pending) order by w.daydate) as days
  from work w group by w.id
 ), projected as (
  select e.id,e.employee_code,e.name,sh.daily_salary as latest,
   coalesce(w.present_count,0) as present_count,coalesce(w.absence_count,0) as absent_count,
   coalesce(w.pending_count,0) as pending_count,
   coalesce(w.missing_count,0) as missing_count,
   round(coalesce(w.paid_workdays,0),4) as all_days,
   round(coalesce(w.work_amount,0)/7,2) as rest,
   case when w.missing_count>0 then null else round(coalesce(w.work_amount,0),2) end as amount,
   jsonb_build_object('rate_mode','weekly_rest_included','work',coalesce(w.days,'[]'::jsonb),'sunday',jsonb_build_object('date',p.starts_on+6,'kind','rest','notes',null,'factor',round(coalesce(w.paid_workdays,0)/6,4),'pending',false),'rest_amount',round(coalesce(w.work_amount,0)/7,2)) as details
  from eligible e
  left join aggregate_work w on w.id=e.id
  left join lateral (select s.daily_salary from public.salary_history s where s.employee_id=e.id and s.effective_date<=least(p.starts_on+5,coalesce(e.termination_date,p.starts_on+5)) and s.voided_at is null order by s.effective_date desc,s.id desc limit 1) sh on true

 )
 select x.id,x.employee_code,x.name,x.latest,x.present_count,x.absent_count,x.pending_count,x.missing_count,x.all_days,x.rest,x.amount,x.details,
  pe.id,pe.calculation_source,pe.attendance_reviewed,(pe.id is null and exists(select 1 from public.payroll_entries gone where gone.period_id=p.id and gone.employee_id=x.id and gone.voided_at is not null))
 from projected x
 left join public.payroll_entries pe on pe.period_id=p.id and pe.employee_id=x.id and pe.voided_at is null
 order by x.id;
end;$$;

create function private.guard_extra_period_dates() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if old.frequency='weekly' and (new.starts_on,new.frequency) is distinct from (old.starts_on,old.frequency)
  and exists(select 1 from public.payroll_extras where week_start=old.starts_on and voided_at is null) then
  raise exception 'Hay percepciones para esta semana; conserva el inicio y la periodicidad.';
 end if;
 return new;
end;$$;
revoke all on function private.guard_extra_period_dates() from public,anon,authenticated;
create trigger guard_extra_period_dates before update of starts_on,frequency on public.payroll_periods for each row execute function private.guard_extra_period_dates();
