-- ============================================================
-- HanBer 云坛 · v9.96 补丁
-- ① 同一手机号可在不同服务器各注册一个独立账号（phone 唯一性改为「按服务器」）
-- ② 一次性邀请码：管理员生成 → 注册时校验 → 用掉即删，但留使用记录
-- ③ 管理员判定：profiles.role in ('admin','super')
-- 可重复执行。
-- ============================================================

-- ① 手机号唯一性：全局 → 按服务器
alter table public.profiles drop constraint if exists profiles_phone_key;
drop index if exists public.profiles_phone_key;
create unique index if not exists profiles_server_phone_key
  on public.profiles (server, phone) where phone is not null;

-- ② 表
create table if not exists public.invite_codes (
  code       text primary key,
  server     text not null default 'huimin',
  note       text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists invite_codes_server_idx on public.invite_codes (server, created_at desc);

create table if not exists public.invite_logs (
  id           bigserial primary key,
  code         text not null,
  server       text not null default 'huimin',
  used_by      uuid,
  used_name    text,
  used_account text,
  used_at      timestamptz not null default now(),
  created_by   uuid,
  note         text
);
create index if not exists invite_logs_server_idx on public.invite_logs (server, used_at desc);

alter table public.invite_codes enable row level security;
alter table public.invite_logs  enable row level security;
-- 不开任何策略：前端只能通过下面的 SECURITY DEFINER 函数访问

-- ③ 统一入口
create or replace function public.hb_invite_admin(
  p_action text,
  p_code   text default null,
  p_note   text default null,
  p_server text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid   uuid := auth.uid();
  v_srv   text := coalesce(nullif(btrim(coalesce(p_server,'')),''), 'huimin');
  v_code  text := upper(btrim(coalesce(p_code,'')));
  v_admin boolean := false;
  v_new   text;
  v_hit   int;
  v_name  text;
  v_mail  text;
  v_cby   uuid;
  v_note  text;
  v_codes jsonb;
  v_logs  jsonb;
begin
  if v_uid is not null then
    select coalesce(role,'user') in ('admin','super')
      into v_admin
      from public.profiles where id = v_uid;
    v_admin := coalesce(v_admin, false);
  end if;

  ---------------------------------------------------------------- check
  if p_action = 'check' then
    if v_code = '' then
      return jsonb_build_object('ok', false, 'reason', 'empty');
    end if;
    -- 学校固定码（旧流程兜底，不消耗、不删除）
    if v_srv = 'huimin' and v_code = 'HMGZ2026' then
      return jsonb_build_object('ok', true, 'legacy', true);
    end if;
    select 1 into v_hit from public.invite_codes where code = v_code and server = v_srv;
    if v_hit is null then
      return jsonb_build_object('ok', false, 'reason', 'bad_code');
    end if;
    return jsonb_build_object('ok', true);
  end if;

  ---------------------------------------------------------------- create
  if p_action = 'create' then
    if not v_admin then
      return jsonb_build_object('ok', false, 'reason', 'forbidden');
    end if;
    for i in 1..8 loop
      v_new := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
      exit when not exists (select 1 from public.invite_codes where code = v_new);
    end loop;
    insert into public.invite_codes (code, server, note, created_by)
    values (v_new, v_srv, nullif(btrim(coalesce(p_note,'')),''), v_uid);
    return jsonb_build_object('ok', true, 'code', v_new);
  end if;

  ---------------------------------------------------------------- revoke
  if p_action = 'revoke' then
    if not v_admin then
      return jsonb_build_object('ok', false, 'reason', 'forbidden');
    end if;
    delete from public.invite_codes where code = v_code and server = v_srv;
    get diagnostics v_hit = row_count;
    return jsonb_build_object('ok', v_hit > 0);
  end if;

  ---------------------------------------------------------------- list
  if p_action = 'list' then
    if not v_admin then
      return jsonb_build_object('ok', false, 'reason', 'forbidden');
    end if;
    select coalesce(jsonb_agg(x order by x->>'created_at' desc), '[]'::jsonb) into v_codes from (
      select jsonb_build_object(
               'code', c.code,
               'note', c.note,
               'server', c.server,
               'created_at', c.created_at,
               'creator', p.username
             ) as x
      from public.invite_codes c
      left join public.profiles p on p.id = c.created_by
      where c.server = v_srv
    ) t;
    select coalesce(jsonb_agg(y order by y->>'used_at' desc), '[]'::jsonb) into v_logs from (
      select jsonb_build_object(
               'code', l.code,
               'used_name', l.used_name,
               'used_account', l.used_account,
               'used_at', l.used_at,
               'note', l.note
             ) as y
      from public.invite_logs l
      where l.server = v_srv
      order by l.used_at desc
      limit 100
    ) t2;
    return jsonb_build_object('ok', true, 'codes', v_codes, 'logs', v_logs, 'is_admin', true);
  end if;

  ---------------------------------------------------------------- consume
  if p_action = 'consume' then
    if v_uid is null then
      return jsonb_build_object('ok', false, 'reason', 'noauth');
    end if;
    if v_code = '' then
      return jsonb_build_object('ok', false, 'reason', 'empty');
    end if;
    select 1 into v_hit from public.invite_codes where code = v_code and server = v_srv;
    if v_hit is null then
      -- 学校固定码：只留记录
      if v_srv = 'huimin' and v_code = 'HMGZ2026' then
        select username, email into v_name, v_mail from public.profiles where id = v_uid;
        insert into public.invite_logs (code, server, used_by, used_name, used_account, note)
        values (v_code, v_srv, v_uid, v_name, v_mail, '学校固定码');
        return jsonb_build_object('ok', true, 'legacy', true);
      end if;
      return jsonb_build_object('ok', false, 'reason', 'bad_code');
    end if;
    select username, email into v_name, v_mail from public.profiles where id = v_uid;
    select created_by, note into v_cby, v_note from public.invite_codes where code = v_code;
    insert into public.invite_logs (code, server, used_by, used_name, used_account, created_by, note)
    values (v_code, v_srv, v_uid, v_name, v_mail, v_cby, v_note);
    delete from public.invite_codes where code = v_code;
    return jsonb_build_object('ok', true);
  end if;

  return jsonb_build_object('ok', false, 'reason', 'unknown_action');
end;
$$;

revoke all on function public.hb_invite_admin(text, text, text, text) from public;
grant execute on function public.hb_invite_admin(text, text, text, text) to anon, authenticated;

-- ④ 新用户注册时把昵称 / 服务器直接写进 profile，少一次补写
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_name text;
  v_srv  text;
begin
  v_name := nullif(btrim(coalesce(new.raw_user_meta_data->>'username','')), '');
  if v_name is null then
    v_name := '用户' || coalesce(right(new.email, 6), 'xxxx') || '-' || substr(replace(new.id::text, '-', ''), 1, 8);
  end if;
  v_srv := nullif(btrim(coalesce(new.raw_user_meta_data->>'server','')), '');
  if v_srv is null then v_srv := 'main'; end if;
  begin
    insert into public.profiles (id, username, email, role, server)
    values (new.id, v_name, new.email, 'user', v_srv)
    on conflict (id) do nothing;
  exception when unique_violation then
    insert into public.profiles (id, username, email, role, server)
    values (new.id,
            '用户' || coalesce(right(new.email, 6), 'xxxx') || '-' || substr(replace(new.id::text, '-', ''), 1, 8),
            new.email, 'user', v_srv)
    on conflict (id) do nothing;
  end;
  return new;
end;
$$;
