-- Vehicle registry, yearly compliance, service history and responsibility changes.
-- Public tables deny direct API access; permission-checked RPCs enforce every change.
alter table public.staff_permissions drop constraint staff_permissions_module_check;
alter table public.staff_permissions add constraint staff_permissions_module_check
 check(module in ('employees','departments','attendance','loans','vacations','bonuses','payroll','documents','weekly_work','vehicles'));

create or replace function private.save_permissions(p_user uuid,p_permissions jsonb,p_reason text) returns void
language plpgsql security definer set search_path='' as $$
declare x jsonb; m text; why text; n int;
begin
 if (select private.staff_role()) is distinct from 'admin' then raise exception 'Solo administrador';end if;
 if not exists(select 1 from public.staff_accounts where id=p_user and role='hr') then raise exception 'Selecciona una cuenta de Recursos Humanos';end if;
 why:=private.clean_reason(p_reason);
 if jsonb_typeof(p_permissions) is distinct from 'array' then raise exception 'Permisos incompletos';end if;
 n:=jsonb_array_length(p_permissions);
 if n not in (8,9,10) then raise exception 'Permisos incompletos';end if;
 if (select count(distinct v->>'module') from jsonb_array_elements(p_permissions) v)<>n then raise exception 'Módulos duplicados';end if;
 perform set_config('ja.audit_reason',why,true);
 for x in select value from jsonb_array_elements(p_permissions) loop
  m:=x->>'module';
  if m not in ('employees','departments','attendance','loans','vacations','bonuses','payroll','documents','weekly_work','vehicles') or jsonb_typeof(x->'can_edit') is distinct from 'boolean' or jsonb_typeof(x->'can_delete') is distinct from 'boolean' then raise exception 'Permisos inválidos';end if;
  insert into public.staff_permissions as sp(staff_id,module,can_edit,can_delete) values(p_user,m,(x->>'can_edit')::boolean,(x->>'can_delete')::boolean)
  on conflict(staff_id,module) do update set can_edit=excluded.can_edit,can_delete=excluded.can_delete
  where (sp.can_edit,sp.can_delete) is distinct from (excluded.can_edit,excluded.can_delete);
 end loop;
 perform set_config('ja.audit_reason','',true);
end;$$;

create table public.vehicles(
 id bigint generated always as identity primary key,
 model text not null check(length(btrim(model)) between 1 and 100),
 plate text not null check(plate ~ '^[A-Z0-9-]{3,12}$'),
 vin text not null check(vin ~ '^[A-HJ-NPR-Z0-9]{17}$'),
 model_year integer not null check(model_year between 1900 and 2100),
 advisor_id bigint references public.employees(id),
 odometer integer check(odometer between 0 and 9999999),
 status text not null default 'operational' check(status in ('operational','maintenance','inactive')),
 notes text check(length(notes)<=2000),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 voided_at timestamptz,voided_by uuid
);
create unique index vehicle_plate_live_uidx on public.vehicles(plate) where voided_at is null;
create unique index vehicle_vin_live_uidx on public.vehicles(vin) where voided_at is null;
create index vehicle_advisor_idx on public.vehicles(advisor_id);
create table public.vehicle_responsibility_history(
 id bigint generated always as identity primary key,
 vehicle_id bigint not null references public.vehicles(id),
 advisor_id bigint references public.employees(id),
 advisor_name text,
 previous_reference text,
 reason text not null,
 changed_at timestamptz not null default now(),
 actor_id uuid
);
create index vehicle_responsibility_vehicle_idx on public.vehicle_responsibility_history(vehicle_id,changed_at desc);
create index vehicle_responsibility_advisor_idx on public.vehicle_responsibility_history(advisor_id);
create table public.vehicle_compliance(
 id bigint generated always as identity primary key,
 vehicle_id bigint not null references public.vehicles(id),
 record_year integer not null check(record_year between 1900 and 2100),
 kind text not null check(kind in ('verification_1','verification_2','tenencia')),
 status text not null default 'pending' check(status in ('pending','completed','not_applicable')),
 due_on date,
 completed_on date,
 amount numeric(12,2) check(amount>=0),
 reference text check(length(reference)<=150),
 notes text check(length(notes)<=2000),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 voided_at timestamptz,voided_by uuid,
 check(status <> 'completed' or completed_on is not null),
 check(status = 'completed' or completed_on is null)
);
create unique index vehicle_compliance_live_uidx on public.vehicle_compliance(vehicle_id,record_year,kind) where voided_at is null;
create index vehicle_compliance_vehicle_idx on public.vehicle_compliance(vehicle_id);
create index vehicle_compliance_year_idx on public.vehicle_compliance(record_year,vehicle_id) where voided_at is null;
create table public.vehicle_services(
 id bigint generated always as identity primary key,
 vehicle_id bigint not null references public.vehicles(id),
 category text not null check(category in ('preventive','corrective','oil','tires','brakes','battery','general','other')),
 description text not null check(length(btrim(description)) between 2 and 500),
 status text not null check(status in ('scheduled','completed')),
 service_on date not null,
 odometer integer check(odometer between 0 and 9999999),
 amount numeric(12,2) check(amount>=0),
 provider text check(length(provider)<=150),
 reference text check(length(reference)<=150),
 next_on date,
 next_km integer check(next_km between 0 and 9999999),
 notes text check(length(notes)<=2000),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 voided_at timestamptz,voided_by uuid,
 check(next_on is null or next_on>=service_on),
 check(next_km is null or odometer is null or next_km>=odometer)
);
create index vehicle_services_vehicle_idx on public.vehicle_services(vehicle_id,service_on desc);
create index vehicle_services_date_idx on public.vehicle_services(service_on,vehicle_id) where voided_at is null;

alter table public.vehicles enable row level security;
alter table public.vehicle_responsibility_history enable row level security;
alter table public.vehicle_compliance enable row level security;
alter table public.vehicle_services enable row level security;
revoke all on public.vehicles,public.vehicle_responsibility_history,public.vehicle_compliance,public.vehicle_services from public,anon,authenticated;
create trigger record_audit after insert or update on public.vehicles for each row execute function private.audit_operation();
create trigger record_audit after insert or update on public.vehicle_compliance for each row execute function private.audit_operation();
create trigger record_audit after insert or update on public.vehicle_services for each row execute function private.audit_operation();
create trigger record_audit after insert on public.vehicle_responsibility_history for each row execute function private.audit_operation();

create function private.vehicle_overview(p_year integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if p_year is null or p_year not between 1900 and 2100 then raise exception 'Año inválido';end if;
 return jsonb_build_object(
 'vehicles',coalesce((select jsonb_agg(to_jsonb(v)||jsonb_build_object('advisor_name',case when e.id is null then null else concat_ws(' ',e.first_name,e.last_name) end,'advisor_active',coalesce(e.status='active' and e.voided_at is null,false)) order by v.model,v.plate) from public.vehicles v left join public.employees e on e.id=v.advisor_id where v.voided_at is null),'[]'::jsonb),
 'advisors',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'name',concat_ws(' ',e.first_name,e.last_name),'code',e.employee_code) order by e.first_name,e.last_name) from public.employees e where e.status='active' and e.voided_at is null and upper(btrim(e.job_title)) in ('ASESOR','ASESORA')),'[]'::jsonb),
 'compliance',coalesce((select jsonb_agg(to_jsonb(c) order by c.vehicle_id,c.kind) from public.vehicle_compliance c join public.vehicles v on v.id=c.vehicle_id and v.voided_at is null where c.record_year=p_year and c.voided_at is null),'[]'::jsonb),
 'services',coalesce((select jsonb_agg(to_jsonb(s) order by s.service_on desc,s.id desc) from public.vehicle_services s join public.vehicles v on v.id=s.vehicle_id and v.voided_at is null where s.service_on>=make_date(p_year,1,1) and s.service_on<make_date(p_year+1,1,1) and s.voided_at is null),'[]'::jsonb),
 'upcoming',coalesce((select jsonb_agg(to_jsonb(q) order by q.due_on nulls last,q.vehicle_id) from (
  select s.vehicle_id,s.category,s.description,s.service_on as due_on,null::integer as due_km,'scheduled' as source,s.id as service_id
  from public.vehicle_services s join public.vehicles v on v.id=s.vehicle_id and v.voided_at is null where s.status='scheduled' and s.voided_at is null
  union all
  select s.vehicle_id,s.category,s.description,s.next_on,s.next_km,'recommendation',s.id
  from (select distinct on(vehicle_id,category) * from public.vehicle_services where status='completed' and voided_at is null order by vehicle_id,category,service_on desc,id desc) s
  join public.vehicles v on v.id=s.vehicle_id and v.voided_at is null where (s.next_on is not null or s.next_km is not null)
  and not exists(select 1 from public.vehicle_services p where p.vehicle_id=s.vehicle_id and p.category=s.category and p.status='scheduled' and p.voided_at is null and p.service_on>=s.service_on)
 )q),'[]'::jsonb)
 );
end;$$;
create function public.vehicle_overview(p_year integer) returns jsonb language sql stable security invoker set search_path='' as $$select private.vehicle_overview(p_year)$$;

create function private.vehicle_history(p_vehicle bigint) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if (select auth.uid()) is null or coalesce((select private.staff_role()),'') not in ('admin','hr') then raise exception 'Sin permiso' using errcode='42501';end if;
 if not exists(select 1 from public.vehicles where id=p_vehicle and voided_at is null) then raise exception 'Vehículo no encontrado';end if;
 return jsonb_build_object(
 'responsibility',coalesce((select jsonb_agg(to_jsonb(x) order by x.changed_at desc,x.id desc) from public.vehicle_responsibility_history x where x.vehicle_id=p_vehicle),'[]'::jsonb),
 'compliance',coalesce((select jsonb_agg(to_jsonb(x) order by x.record_year desc,x.kind) from (select * from public.vehicle_compliance where vehicle_id=p_vehicle and voided_at is null order by record_year desc,kind limit 150)x),'[]'::jsonb),
 'services',coalesce((select jsonb_agg(to_jsonb(x) order by x.service_on desc,x.id desc) from (select * from public.vehicle_services where vehicle_id=p_vehicle and voided_at is null order by service_on desc,id desc limit 100)x),'[]'::jsonb));
end;$$;
create function public.vehicle_history(p_vehicle bigint) returns jsonb language sql stable security invoker set search_path='' as $$select private.vehicle_history(p_vehicle)$$;

create function private.change_vehicle(p_kind text,p_id bigint,p_vehicle bigint,p_action text,p_data jsonb,p_reason text) returns bigint
language plpgsql security definer set search_path='' as $$
declare uid uuid:=(select auth.uid()); why text; v public.vehicles%rowtype; c public.vehicle_compliance%rowtype; s public.vehicle_services%rowtype;
 rid bigint; aid bigint; aname text; st text; kind text; yr integer; svc_date date;
begin
 if uid is null or p_kind is null or p_action is null or p_kind not in ('vehicle','compliance','service') or p_action not in ('save','void') or not private.can_change('vehicles',case when p_action='void' then 'void' else 'edit' end) then raise exception 'Sin permiso para esta operación' using errcode='42501';end if;
 if p_action='void' and p_id is null then raise exception 'Registro inválido';end if;
 if p_action='save' and jsonb_typeof(p_data) is distinct from 'object' then raise exception 'Datos inválidos';end if;
 why:=case when p_id is null then coalesce(nullif(btrim(p_reason),''),'Alta de registro de vehículos') else private.clean_reason(p_reason) end;
 perform set_config('ja.audit_reason',why,true);
 if p_kind='vehicle' then
  if p_id is not null then select * into v from public.vehicles where id=p_id and voided_at is null for update;if not found then raise exception 'Vehículo no encontrado';end if;end if;
  if p_action='void' then
   update public.vehicles set voided_at=now(),voided_by=uid,updated_at=now() where id=p_id;
   rid:=p_id;
  else
   aid:=nullif(p_data->>'advisor_id','')::bigint;
   if aid is not null then
    select concat_ws(' ',first_name,last_name) into aname from public.employees where id=aid and ((status='active' and voided_at is null and upper(btrim(job_title)) in ('ASESOR','ASESORA')) or aid=v.advisor_id);
    if not found then raise exception 'Selecciona un asesor activo';end if;
   end if;
   if p_id is null then
    insert into public.vehicles(model,plate,vin,model_year,advisor_id,odometer,status,notes)
     values(upper(btrim(p_data->>'model')),upper(replace(btrim(p_data->>'plate'),' ','')),upper(btrim(p_data->>'vin')),(p_data->>'model_year')::integer,aid,nullif(p_data->>'odometer','')::integer,coalesce(p_data->>'status','operational'),nullif(btrim(p_data->>'notes'),'')) returning id into rid;
   else
    update public.vehicles set model=upper(btrim(p_data->>'model')),plate=upper(replace(btrim(p_data->>'plate'),' ','')),vin=upper(btrim(p_data->>'vin')),model_year=(p_data->>'model_year')::integer,advisor_id=aid,odometer=nullif(p_data->>'odometer','')::integer,status=p_data->>'status',notes=nullif(btrim(p_data->>'notes'),''),updated_at=now() where id=p_id;
    rid:=p_id;
   end if;
   if p_id is null or aid is distinct from v.advisor_id then
    insert into public.vehicle_responsibility_history(vehicle_id,advisor_id,advisor_name,reason,actor_id) values(rid,aid,aname,why,uid);
   end if;
  end if;
 else
  -- Serialize changes by vehicle to prevent saving child records to an annulled unit.
  select * into v from public.vehicles where id=p_vehicle and voided_at is null for update; if not found then raise exception 'Vehículo no encontrado';end if;
  if p_kind='compliance' then
   if p_id is not null then select * into c from public.vehicle_compliance where id=p_id and vehicle_id=p_vehicle and voided_at is null for update;if not found then raise exception 'Trámite no encontrado';end if;end if;
   if p_action='void' then update public.vehicle_compliance set voided_at=now(),voided_by=uid,updated_at=now() where id=p_id;rid:=p_id;
   else
    yr:=(p_data->>'record_year')::integer;kind:=p_data->>'kind';st:=p_data->>'status';
    if st='completed' and nullif(p_data->>'completed_on','')::date>(now() at time zone 'America/Mexico_City')::date then raise exception 'La fecha del trámite realizado no puede ser futura';end if;
    if p_id is not null and (yr,kind) is distinct from (c.record_year,c.kind) then raise exception 'El año y el tipo del trámite no se pueden cambiar';end if;
    if p_id is null then
     insert into public.vehicle_compliance(vehicle_id,record_year,kind,status,due_on,completed_on,amount,reference,notes) values(p_vehicle,yr,kind,st,nullif(p_data->>'due_on','')::date,case when st='completed' then nullif(p_data->>'completed_on','')::date else null end,nullif(p_data->>'amount','')::numeric,nullif(btrim(p_data->>'reference'),''),nullif(btrim(p_data->>'notes'),'')) returning id into rid;
    else
     update public.vehicle_compliance set status=st,due_on=nullif(p_data->>'due_on','')::date,completed_on=case when st='completed' then nullif(p_data->>'completed_on','')::date else null end,amount=nullif(p_data->>'amount','')::numeric,reference=nullif(btrim(p_data->>'reference'),''),notes=nullif(btrim(p_data->>'notes'),''),updated_at=now() where id=p_id;rid:=p_id;
    end if;
   end if;
  else
   if p_id is not null then select * into s from public.vehicle_services where id=p_id and vehicle_id=p_vehicle and voided_at is null for update;if not found then raise exception 'Servicio no encontrado';end if;end if;
   if p_action='void' then update public.vehicle_services set voided_at=now(),voided_by=uid,updated_at=now() where id=p_id;rid:=p_id;
   else
    st:=p_data->>'status';svc_date:=(p_data->>'service_on')::date;
    if st='completed' and svc_date>(now() at time zone 'America/Mexico_City')::date then raise exception 'La fecha de un servicio realizado no puede ser futura';end if;
    if p_id is null then
     insert into public.vehicle_services(vehicle_id,category,description,status,service_on,odometer,amount,provider,reference,next_on,next_km,notes)
     values(p_vehicle,p_data->>'category',btrim(p_data->>'description'),st,svc_date,nullif(p_data->>'odometer','')::integer,nullif(p_data->>'amount','')::numeric,nullif(btrim(p_data->>'provider'),''),nullif(btrim(p_data->>'reference'),''),nullif(p_data->>'next_on','')::date,nullif(p_data->>'next_km','')::integer,nullif(btrim(p_data->>'notes'),'')) returning id into rid;
    else
     update public.vehicle_services set category=p_data->>'category',description=btrim(p_data->>'description'),status=st,service_on=svc_date,odometer=nullif(p_data->>'odometer','')::integer,amount=nullif(p_data->>'amount','')::numeric,provider=nullif(btrim(p_data->>'provider'),''),reference=nullif(btrim(p_data->>'reference'),''),next_on=nullif(p_data->>'next_on','')::date,next_km=nullif(p_data->>'next_km','')::integer,notes=nullif(btrim(p_data->>'notes'),''),updated_at=now() where id=p_id;rid:=p_id;
    end if;
   end if;
  end if;
 end if;
 perform set_config('ja.audit_reason','',true);
 return rid;
end;$$;
create function public.change_vehicle(p_kind text,p_id bigint,p_vehicle bigint,p_action text,p_data jsonb,p_reason text) returns bigint
language sql security invoker set search_path='' as $$select private.change_vehicle(p_kind,p_id,p_vehicle,p_action,p_data,p_reason)$$;
revoke all on function private.vehicle_overview(integer),public.vehicle_overview(integer),private.vehicle_history(bigint),public.vehicle_history(bigint),private.change_vehicle(text,bigint,bigint,text,jsonb,text),public.change_vehicle(text,bigint,bigint,text,jsonb,text) from public,anon,authenticated;
grant execute on function private.vehicle_overview(integer),public.vehicle_overview(integer),private.vehicle_history(bigint),public.vehicle_history(bigint),private.change_vehicle(text,bigint,bigint,text,jsonb,text),public.change_vehicle(text,bigint,bigint,text,jsonb,text) to authenticated;
