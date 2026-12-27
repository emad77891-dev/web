-- Cap Emad Hamdy — شغّل الملف مرة واحدة في Supabase > SQL Editor على مشروع جديد
begin;

create table branches(id uuid primary key default gen_random_uuid(), name_ar text not null, name_en text not null, address_ar text not null, address_en text not null, phone text not null, map_url text default '', active boolean not null default true);
create table programs(id uuid primary key default gen_random_uuid(), icon text not null default '🏊', name_ar text not null, name_en text not null, desc_ar text not null default '', desc_en text not null default '', active boolean not null default true);
create table packages(id uuid primary key default gen_random_uuid(), name_ar text not null, name_en text not null, price numeric(10,2) not null check(price>=0), sessions int not null check(sessions>0), days int not null check(days>0), desc_ar text default '', desc_en text default '', active boolean not null default true);
create table profiles(id uuid primary key references auth.users on delete cascade, email text not null, full_name text not null check(length(full_name) between 3 and 80),
  phone text not null check(phone ~ '^01[0125][0-9]{8}$'), whatsapp text not null check(whatsapp ~ '^01[0125][0-9]{8}$'), dob date not null check(dob > '1920-01-01'),
  branch_id uuid references branches, program_id uuid references programs, level text not null default 'beginner' check(level in('beginner','intermediate','advanced','competitive')),
  role text not null default 'customer' check(role in('customer','coach','admin')), active boolean not null default true, created_at timestamptz not null default now());
create table coaches(id uuid primary key default gen_random_uuid(), name text not null, bio text default '', user_id uuid unique references profiles, active boolean not null default true);
create table slots(id uuid primary key default gen_random_uuid(), branch_id uuid not null references branches, program_id uuid not null references programs, coach_id uuid references coaches,
  weekday int not null check(weekday between 0 and 6), start_time time not null, capacity int not null check(capacity>0), active boolean not null default true);
create table testimonials(id uuid primary key default gen_random_uuid(), name text not null, text text not null, active boolean not null default true);
create table subscriptions(id uuid primary key default gen_random_uuid(), user_id uuid not null references profiles, package_id uuid not null references packages, branch_id uuid not null references branches, program_id uuid not null references programs,
  total int not null, remaining int not null, days int not null, status text not null default 'pending' check(status in('pending','active','cancelled')), start_date date, end_date date, created_at timestamptz not null default now(), check(remaining between 0 and total));
create table bookings(id uuid primary key default gen_random_uuid(), user_id uuid not null references profiles, subscription_id uuid not null references subscriptions, slot_id uuid not null references slots,
  date date not null, start_time time not null, status text not null default 'booked' check(status in('booked','attended','absent','cancelled')), consumed boolean not null default false);
create unique index bookings_no_double on bookings(user_id,date,start_time) where status<>'cancelled';
create sequence receipt_seq start 1001;
create table payments(id uuid primary key default gen_random_uuid(), user_id uuid not null references profiles, subscription_id uuid not null references subscriptions, amount numeric(10,2) not null, method text not null check(method in('cash','online')),
  status text not null default 'pending' check(status in('pending','paid','cancelled')), receipt_no bigint not null default nextval('receipt_seq') unique, gateway_ref text, created_at timestamptz not null default now(), paid_at date);
create table notifications(id uuid primary key default gen_random_uuid(), user_id uuid not null references profiles on delete cascade, text_ar text not null, text_en text not null, read boolean not null default false, created_at timestamptz not null default now());
create table messages(id uuid primary key default gen_random_uuid(), name text not null check(length(name) between 2 and 80), phone text not null check(phone ~ '^01[0125][0-9]{8}$'), body text not null check(length(body) between 5 and 1000), created_at timestamptz not null default now());
create table content(id int primary key check(id=1), data jsonb not null default '{}');

create index on subscriptions(user_id); create index on bookings(slot_id,date); create index on bookings(subscription_id); create index on payments(user_id); create index on payments(subscription_id); create index on notifications(user_id); create index on slots(branch_id,program_id);

-- ===== helpers =====
create function is_admin() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from profiles where id=auth.uid() and role='admin' and active) $$;
create function is_active() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from profiles where id=auth.uid() and active) $$;
-- الخصوصية: المالك (admin) فقط يرى بيانات العملاء. المدربون بلا صلاحية.
create function coaches_slot(p_slot uuid) returns boolean language sql immutable set search_path=public as $$ select false $$;
create function coaches_user(p_user uuid) returns boolean language sql immutable set search_path=public as $$ select false $$;
create function cairo_now() returns timestamp language sql stable set search_path=public as $$ select now() at time zone 'Africa/Cairo' $$;

-- إنشاء الملف الشخصي عند التسجيل (الدور دائمًا customer)
create function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
declare m jsonb := new.raw_user_meta_data;
begin
  insert into profiles(id,email,full_name,phone,whatsapp,dob,branch_id,program_id,level)
  values(new.id,new.email,trim(m->>'full_name'),m->>'phone',m->>'whatsapp',(m->>'dob')::date,nullif(m->>'branch_id','')::uuid,nullif(m->>'program_id','')::uuid,coalesce(m->>'level','beginner'));
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- العميل لا يغيّر دوره أو حالته أو بريده
create function guard_profile() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is not null and not is_admin() and (new.role<>old.role or new.active<>old.active or new.email<>old.email or new.id<>old.id) then raise exception 'FORBIDDEN'; end if;
  return new;
end $$;
create trigger guard_profile before update on profiles for each row execute function guard_profile();

-- ===== RLS =====
do $$ declare t text; begin
  foreach t in array array['branches','programs','packages','profiles','coaches','slots','testimonials','subscriptions','bookings','payments','notifications','messages','content'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
  foreach t in array array['branches','programs','packages','coaches','slots','testimonials','content'] loop
    execute format('create policy public_read on %I for select using (true)', t);
    execute format('create policy admin_write on %I for all to authenticated using (is_admin()) with check (is_admin())', t);
  end loop;
end $$;
create policy p_read on profiles for select to authenticated using (id=auth.uid() or is_admin() or coaches_user(id));
create policy p_update on profiles for update to authenticated using ((id=auth.uid() and active) or is_admin()) with check (id=auth.uid() or is_admin());
create policy s_read on subscriptions for select to authenticated using (user_id=auth.uid() or is_admin());
create policy s_admin on subscriptions for update to authenticated using (is_admin()) with check (is_admin());
create policy b_read on bookings for select to authenticated using (user_id=auth.uid() or is_admin() or coaches_slot(slot_id));
create policy pay_read on payments for select to authenticated using (user_id=auth.uid() or is_admin());
create policy n_read on notifications for select to authenticated using (user_id=auth.uid() or is_admin());
create policy n_update on notifications for update to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());
revoke update on notifications from anon, authenticated; grant update(read) on notifications to authenticated;
create policy m_insert on messages for insert to anon, authenticated with check (true);
create policy m_read on messages for select to authenticated using (is_admin());
create policy m_delete on messages for delete to authenticated using (is_admin());

-- ===== العمليات الحساسة (لا يوجد insert مباشر من العميل) =====
create function slot_load() returns table(slot_id uuid, date date, booked int) language sql stable security definer set search_path=public as $$
  select b.slot_id, b.date, count(*)::int from bookings b where b.status<>'cancelled' and b.date >= cairo_now()::date group by 1,2 $$;

create function subscribe(p_package uuid, p_branch uuid, p_program uuid, p_method text, p_user uuid default null) returns uuid language plpgsql security definer set search_path=public as $$
declare target uuid := coalesce(p_user,auth.uid()); k packages; sid uuid; pid uuid;
begin
  if not is_active() then raise exception 'AUTH'; end if;
  if target<>auth.uid() and not is_admin() then raise exception 'FORBIDDEN'; end if;
  select * into k from packages where id=p_package and active;
  if not found or p_method not in('cash','online') or not exists(select 1 from branches where id=p_branch and active) or not exists(select 1 from programs where id=p_program and active) then raise exception 'INVALID'; end if;
  perform 1 from profiles where id=target for update;
  if exists(select 1 from subscriptions where user_id=target and package_id=p_package and branch_id=p_branch and program_id=p_program and status='pending') then raise exception 'PENDING_EXISTS'; end if;
  insert into subscriptions(user_id,package_id,branch_id,program_id,total,remaining,days) values(target,k.id,p_branch,p_program,k.sessions,k.sessions,k.days) returning id into sid;
  insert into payments(user_id,subscription_id,amount,method) values(target,sid,k.price,p_method) returning id into pid;
  insert into notifications(user_id,text_ar,text_en) values(target,'تم تسجيل طلب الاشتراك وهو بانتظار الدفع','Subscription order created, awaiting payment');
  return pid;
end $$;

create function set_payment(p_id uuid, p_status text) returns void language plpgsql security definer set search_path=public as $$
declare p payments; today date := cairo_now()::date;
begin
  -- service_role (Webhook بوابة الدفع) مسموح له
  if not (is_admin() or coalesce(auth.role(),'')='service_role') then raise exception 'FORBIDDEN'; end if;
  select * into p from payments where id=p_id for update;
  if not found or p.status='cancelled' or p.status=p_status or p_status not in('paid','cancelled') then raise exception 'INVALID'; end if;
  update payments set status=p_status, paid_at=case when p_status='paid' then today else paid_at end where id=p_id;
  if p_status='paid' then
    update subscriptions set status='active', start_date=today, end_date=today+days-1 where id=p.subscription_id;
    insert into notifications(user_id,text_ar,text_en) values(p.user_id,'تم تأكيد الدفع وتفعيل اشتراكك','Payment confirmed, subscription active');
  else
    update subscriptions set status='cancelled' where id=p.subscription_id;
    update bookings set status='cancelled' where subscription_id=p.subscription_id and status='booked';
    insert into notifications(user_id,text_ar,text_en) values(p.user_id,'تم إلغاء طلب الدفع','Payment was cancelled');
  end if;
end $$;

create function book_session(p_slot uuid, p_date date, p_sub uuid) returns void language plpgsql security definer set search_path=public as $$
declare s subscriptions; sl slots; n timestamp := cairo_now();
begin
  if not is_active() then raise exception 'AUTH'; end if;
  select * into s from subscriptions where id=p_sub for update;          -- يمنع تجاوز عدد الحصص
  if not found or (s.user_id<>auth.uid() and not is_admin()) then raise exception 'FORBIDDEN'; end if;
  if s.status<>'active' or p_date<s.start_date or p_date>s.end_date then raise exception 'SUB_INACTIVE'; end if;
  select * into sl from slots where id=p_slot for update;                -- يمنع تجاوز سعة الحصة
  if not found or not sl.active or sl.branch_id<>s.branch_id or sl.program_id<>s.program_id or extract(dow from p_date)<>sl.weekday or (p_date+sl.start_time)<=n then raise exception 'SLOT'; end if;
  if exists(select 1 from bookings where user_id=s.user_id and date=p_date and start_time=sl.start_time and status<>'cancelled') then raise exception 'DOUBLE'; end if;
  if (select count(*) from bookings where slot_id=p_slot and date=p_date and status<>'cancelled') >= sl.capacity then raise exception 'FULL'; end if;
  if (select count(*) from bookings where subscription_id=s.id and status='booked') >= s.remaining then raise exception 'NO_SESSIONS'; end if;
  insert into bookings(user_id,subscription_id,slot_id,date,start_time) values(s.user_id,s.id,p_slot,p_date,sl.start_time);
  insert into notifications(user_id,text_ar,text_en) values(s.user_id, format('تأكيد الحجز: %s الساعة %s',p_date,to_char(sl.start_time,'HH24:MI')), format('Booking confirmed: %s at %s',p_date,to_char(sl.start_time,'HH24:MI')));
end $$;

create function cancel_booking(p_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare b bookings;
begin
  if not is_active() then raise exception 'AUTH'; end if;
  select * into b from bookings where id=p_id for update;
  if not found or (b.user_id<>auth.uid() and not is_admin()) then raise exception 'FORBIDDEN'; end if;
  if b.status<>'booked' or (not is_admin() and (b.date+b.start_time)<=cairo_now()) then raise exception 'INVALID'; end if;
  update bookings set status='cancelled' where id=p_id;
end $$;

create function mark_attendance(p_id uuid, p_status text) returns void language plpgsql security definer set search_path=public as $$
declare b bookings; will boolean;
begin
  select * into b from bookings where id=p_id for update;
  if not found or not (is_admin() or coaches_slot(b.slot_id)) then raise exception 'FORBIDDEN'; end if;
  if b.status='cancelled' or p_status not in('booked','attended','absent') then raise exception 'INVALID'; end if;
  if b.date>cairo_now()::date then raise exception 'FUTURE'; end if;
  will := p_status='attended' or (p_status='absent' and coalesce((select (data->>'absent_consumes')::boolean from content where id=1),true));
  if will and not b.consumed then
    update subscriptions set remaining=remaining-1 where id=b.subscription_id and remaining>0;
    if not found then raise exception 'NO_SESSIONS'; end if;
  elsif b.consumed and not will then
    update subscriptions set remaining=least(total,remaining+1) where id=b.subscription_id;
  end if;
  update bookings set status=p_status, consumed=will where id=p_id;
end $$;

revoke execute on function subscribe, set_payment, book_session, cancel_booking, mark_attendance from public, anon;
grant execute on function subscribe, book_session, cancel_booking, mark_attendance to authenticated;
grant execute on function set_payment to authenticated, service_role;

revoke execute on function handle_new_user, guard_profile from public, anon, authenticated;
revoke execute on function is_admin, is_active, coaches_slot, coaches_user, slot_load from public, anon;
grant execute on function is_admin, is_active, coaches_slot, coaches_user, slot_load to authenticated;

-- ===== البيانات الأولية =====
insert into branches(name_ar,name_en,address_ar,address_en,phone) select a,b,a||'، '||c,b||', '||d,'01060147698' from (values
 ('المنصورة','Mansoura','الدقهلية','Dakahlia'),('بلقاس','Belqas','الدقهلية','Dakahlia'),('نبروه','Nabrouh','الدقهلية','Dakahlia')) v(a,b,c,d);
insert into programs(icon,name_ar,name_en,desc_ar,desc_en) values
 ('🐬','سباحة الأطفال','Kids lessons','أمان وثقة في الماء من خلال اللعب المنظم','Water safety and confidence through guided play'),
 ('🏊','سباحة الكبار','Adult lessons','ابدأ في أي عمر بخطوات مريحة','Start at any age, at a comfortable pace'),
 ('🌊','كورس المبتدئين','Beginner course','الطفو والتنفس وحركة الرجلين','Floating, breathing and kicking'),
 ('⚡','تدريب متقدم','Advanced training','تحسين التكنيك للسباحات الأربع','Refine all four strokes'),
 ('⭐','تدريب خاص','Private lessons','مدرب واحد وخطة على مقاسك','One coach, a plan built for you'),
 ('🏆','فرق البطولات','Competitive team','لياقة وسرعة وبدايات ودورانات','Fitness, speed, starts and turns');
insert into packages(name_ar,name_en,sessions,days,price) values('باقة 8 حصص','8 sessions',8,45,1000),('باقة 12 حصة','12 sessions',12,60,1500),('تدريب VIP خاص','Private VIP',8,45,2500);
insert into content(id,data) values(1,'{}');
-- المواعيد: 3 مجموعات أيام، كل حصة ساعة من 3 العصر إلى 10 مساءً
alter table slots alter column program_id drop not null;
delete from slots s where not exists(select 1 from bookings b where b.slot_id=s.id);
insert into slots(branch_id,program_id,weekday,start_time,capacity)
select b.id, null, d, make_time(h,0,0), 10 from branches b cross join unnest(array[5,6,0,2,1,3]) d cross join generate_series(15,21) h;

create function book_group(p_sub uuid, p_days int[], p_time time) returns int language plpgsql security invoker set search_path=public as $$
declare s subscriptions; r record; need int; done int := 0;
begin
  if p_days not in ('{5,6}'::int[], '{0,2}'::int[], '{1,3}'::int[]) then raise exception 'INVALID'; end if;
  select * into s from subscriptions where id=p_sub;
  if not found then raise exception 'FORBIDDEN'; end if;
  if s.status<>'active' then raise exception 'SUB_INACTIVE'; end if;
  need := s.remaining - (select count(*) from bookings where subscription_id=s.id and status='booked');
  if need<1 then raise exception 'NO_SESSIONS'; end if;
  for r in
    select d::date as day, sl.id as slot
    from generate_series(greatest(s.start_date, cairo_now()::date)::timestamp, s.end_date::timestamp, interval '1 day') d
    join slots sl on sl.weekday=extract(dow from d) and sl.weekday=any(p_days) and sl.branch_id=s.branch_id and sl.start_time=p_time and sl.active and (sl.program_id is null or sl.program_id=s.program_id)
    order by d
  loop
    exit when done>=need;
    begin
      perform book_session(r.slot, r.day, p_sub);
      done := done+1;
    exception when raise_exception then
      if sqlerrm not in ('FULL','DOUBLE','SLOT') then raise; end if;
    end;
  end loop;
  if done=0 then raise exception 'SLOT'; end if;
  return done;
end $$;
revoke execute on function book_group from public, anon;
grant execute on function book_group to authenticated;
-- صلاحية شهر
update packages set days=30 where name_en in('8 sessions','12 sessions','Private VIP');
-- برايفت خاص + حد المجموعة 5
alter table programs add column is_private boolean not null default false;
alter table packages add column is_private boolean not null default false;
update programs set is_private=true where icon='⭐';
update packages set is_private=true where name_en='Private VIP';
update slots set capacity=5 where program_id is null;
insert into slots(branch_id,program_id,weekday,start_time,capacity)
select b.id, p.id, d, make_time(h,0,0), 1 from branches b cross join programs p cross join unnest(array[5,6,0,2,1,3]) d cross join generate_series(15,21) h where p.is_private;

create function check_sub_private() returns trigger language plpgsql set search_path=public as $$
begin
  if (select is_private from packages where id=new.package_id) is distinct from (select is_private from programs where id=new.program_id) then raise exception 'PRIVATE_MATCH'; end if;
  return new;
end $$;
create trigger check_sub_private before insert on subscriptions for each row execute function check_sub_private();

create function check_booking_private() returns trigger language plpgsql set search_path=public as $$
begin
  if (select program_id from slots where id=new.slot_id) is null and (select p.is_private from subscriptions s join programs p on p.id=s.program_id where s.id=new.subscription_id) then raise exception 'SLOT'; end if;
  return new;
end $$;
create trigger check_booking_private before insert on bookings for each row execute function check_booking_private();
revoke execute on function check_sub_private, check_booking_private from public, anon, authenticated;
commit;
-- بعد إنشاء حسابك من الموقع، اجعله مديرًا (استبدل البريد):
-- update profiles set role='admin' where email='you@example.com';
