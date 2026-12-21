-- v9.103 邀请码绑定「账号ID」：发码时就规定账号ID，备注属于账号ID，码用完即注销
-- 适用：ALPHA（lafqkleljkmaaiqaxlzy）、HUIMING（ztmsbsykzciwzfcpwnut），可重复执行。

alter table public.invite_codes add column if not exists account_id text;
alter table public.invite_logs  add column if not exists account_id text;

create unique index if not exists invite_codes_account_uq
  on public.invite_codes (server, lower(account_id))
  where account_id is not null;

drop function if exists public.hb_invite_admin(text, text, text, text, text);

create or replace function public.hb_invite_admin(
  p_action  text,
  p_code    text default null,
  p_note    text default null,
  p_server  text default null,
  p_q       text default null,
  p_account text default null
) returns jsonb
language plpgsql
security definer
set search_path to public, auth
as $$
declare
  v_uid   uuid := auth.uid();
  v_srv   text := coalesce(nullif(btrim(coalesce(p_server,'')),''), 'huimin');
  v_code  text := upper(btrim(coalesce(p_code,'')));
  v_q     text := btrim(coalesce(p_q,''));
  v_acc   text := btrim(coalesce(p_account,''));
  v_admin boolean := false;
  v_new   text;
  v_hit   int;
  v_name  text;
  v_mail  text;
  v_cby   uuid;
  v_note  text;
  v_cacc  text;
  v_codes jsonb;
  v_logs  jsonb;
  v_rows  jsonb;
begin
  if v_uid is not null then
    select coalesce(role,'user') in ('admin','super') into v_admin
      from public.profiles where id = v_uid;
    v_admin := coalesce(v_admin, false);
  end if;

  ---------------------------------------------------------------- check（注册页预检：返回这个码绑定的账号ID）
  if p_action = 'check' then
    if v_code = '' then return jsonb_build_object('ok', false, 'reason', 'empty'); end if;
    select account_id, note into v_cacc, v_note
      from public.invite_codes where code = v_code and server = v_srv;
    if not found then return jsonb_build_object('ok', false, 'reason', 'bad_code'); end if;
    if v_cacc is not null and exists (
         select 1 from public.profiles where lower(username) = lower(v_cacc)
       ) then
      return jsonb_build_object('ok', false, 'reason', 'id_taken', 'account_id', v_cacc);
    end if;
    return jsonb_build_object('ok', true, 'account_id', v_cacc, 'note', v_note);
  end if;

  ---------------------------------------------------------------- create（必须规定账号ID）
  if p_action = 'create' then
    if not v_admin then return jsonb_build_object('ok', false, 'reason', 'forbidden'); end if;
    if v_acc = '' then return jsonb_build_object('ok', false, 'reason', 'need_account'); end if;
    if v_acc !~ '^[A-Za-z0-9_-]{3,20}$' then
      return jsonb_build_object('ok', false, 'reason', 'bad_account');
    end if;
    if exists (select 1 from public.profiles where lower(username) = lower(v_acc)) then
      return jsonb_build_object('ok', false, 'reason', 'id_taken');
    end if;
    if exists (select 1 from public.invite_codes where server = v_srv and lower(account_id) = lower(v_acc)) then
      return jsonb_build_object('ok', false, 'reason', 'account_exists');
    end if;
    if exists (select 1 from public.invite_logs where server = v_srv and lower(account_id) = lower(v_acc)) then
      return jsonb_build_object('ok', false, 'reason', 'account_used');
    end if;
    if v_code <> '' then
      if v_code !~ '^[A-Z0-9]{4,16}$' then return jsonb_build_object('ok', false, 'reason', 'bad_format'); end if;
      if exists (select 1 from public.invite_codes where code = v_code) then
        return jsonb_build_object('ok', false, 'reason', 'exists'); end if;
      if exists (select 1 from public.invite_logs where code = v_code) then
        return jsonb_build_object('ok', false, 'reason', 'used_before'); end if;
      v_new := v_code;
    else
      v_new := null;
      for i in 1..8 loop
        v_new := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
        exit when not exists (select 1 from public.invite_codes where code = v_new);
      end loop;
    end if;
    begin
      insert into public.invite_codes (code, server, note, account_id, created_by)
      values (v_new, v_srv, nullif(btrim(coalesce(p_note,'')),''), v_acc, v_uid);
    exception when unique_violation then
      return jsonb_build_object('ok', false, 'reason', 'exists');
    end;
    return jsonb_build_object('ok', true, 'code', v_new, 'account_id', v_acc, 'custom', (v_code <> ''));
  end if;

  ---------------------------------------------------------------- revoke
  if p_action = 'revoke' then
    if not v_admin then return jsonb_build_object('ok', false, 'reason', 'forbidden'); end if;
    delete from public.invite_codes where code = v_code and server = v_srv;
    get diagnostics v_hit = row_count;
    return jsonb_build_object('ok', v_hit > 0);
  end if;

  ---------------------------------------------------------------- note（备注属于账号ID，可后期改）
  if p_action = 'note' then
    if not v_admin then return jsonb_build_object('ok', false, 'reason', 'forbidden'); end if;
    v_hit := 0;
    if v_acc <> '' then
      update public.invite_logs set note = nullif(btrim(coalesce(p_note,'')),'')
       where server = v_srv and lower(account_id) = lower(v_acc);
      get diagnostics v_hit = row_count;
      update public.invite_codes set note = nullif(btrim(coalesce(p_note,'')),'')
       where server = v_srv and lower(account_id) = lower(v_acc);
      return jsonb_build_object('ok', true, 'updated', greatest(v_hit, 1));
    end if;
    if v_code = '' then return jsonb_build_object('ok', false, 'reason', 'empty'); end if;
    update public.invite_logs set note = nullif(btrim(coalesce(p_note,'')),'')
     where code = v_code and server = v_srv;
    get diagnostics v_hit = row_count;
    if v_hit = 0 then
      update public.invite_codes set note = nullif(btrim(coalesce(p_note,'')),'')
       where code = v_code and server = v_srv;
      get diagnostics v_hit = row_count;
      if v_hit = 0 then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
    end if;
    return jsonb_build_object('ok', true, 'updated', v_hit);
  end if;

  ---------------------------------------------------------------- list
  if p_action = 'list' then
    if not v_admin then return jsonb_build_object('ok', false, 'reason', 'forbidden'); end if;
    select coalesce(jsonb_agg(x order by x->>'created_at' desc), '[]'::jsonb) into v_codes from (
      select jsonb_build_object(
               'code', c.code,
               'account_id', c.account_id,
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
               'account_id', l.account_id,
               'used_name', l.used_name,
               'used_account', l.used_account,
               'used_by', l.used_by,
               'used_at', l.used_at,
               'note', l.note,
               'level', p.level,
               'role', p.role
             ) as y
      from public.invite_logs l
      left join public.profiles p on p.id = l.used_by
      where l.server = v_srv
      order by l.used_at desc
      limit 100
    ) t2;
    return jsonb_build_object('ok', true, 'codes', v_codes, 'logs', v_logs, 'is_admin', true);
  end if;

  ---------------------------------------------------------------- find（账号ID / 备注 / 码 / 昵称 / 手机号）
  if p_action = 'find' then
    if not v_admin then return jsonb_build_object('ok', false, 'reason', 'forbidden'); end if;
    if length(v_q) < 1 then return jsonb_build_object('ok', true, 'rows', '[]'::jsonb); end if;
    select coalesce(jsonb_agg(r order by r->>'used_at' desc), '[]'::jsonb) into v_rows from (
      select jsonb_build_object(
               'code', l.code,
               'account_id', coalesce(l.account_id, p.username),
               'note', l.note,
               'used_name', coalesce(l.used_name, p.username),
               'used_account', coalesce(l.used_account, p.email, p.phone),
               'used_at', l.used_at,
               'used_by', coalesce(l.used_by, p.id),
               'level', p.level,
               'role', p.role,
               'joined', p.created_at
             ) as r
      from public.invite_logs l
      left join public.profiles p on p.id = l.used_by
      where l.server = v_srv
        and (
          coalesce(l.account_id,'') ilike '%' || v_q || '%'
          or l.code ilike '%' || v_q || '%'
          or coalesce(l.note,'') ilike '%' || v_q || '%'
          or coalesce(l.used_name,'') ilike '%' || v_q || '%'
          or coalesce(l.used_account,'') ilike '%' || v_q || '%'
          or coalesce(p.username,'') ilike '%' || v_q || '%'
        )
      order by l.used_at desc
      limit 50
    ) t3;
    return jsonb_build_object('ok', true, 'rows', v_rows);
  end if;

  ---------------------------------------------------------------- consume（用掉即注销，账号ID 强制绑定）
  if p_action = 'consume' then
    if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'noauth'); end if;
    if v_code = '' then return jsonb_build_object('ok', false, 'reason', 'empty'); end if;
    select account_id, note, created_by into v_cacc, v_note, v_cby
      from public.invite_codes where code = v_code and server = v_srv;
    if not found then return jsonb_build_object('ok', false, 'reason', 'bad_code'); end if;

    select username into v_name from public.profiles where id = v_uid;
    select coalesce(nullif(btrim(coalesce(phone,'')),''), email) into v_mail from public.profiles where id = v_uid;
    if v_name is null then
      select coalesce(u.raw_user_meta_data->>'username', split_part(u.email,'@',1))
        into v_name from auth.users u where u.id = v_uid;
    end if;
    if v_mail is null then
      select u.email into v_mail from auth.users u where u.id = v_uid;
    end if;

    /* 账号ID 与账号绑定：以码里规定的为准 */
    if v_cacc is not null and v_cacc <> '' then
      begin
        update public.profiles set username = v_cacc
         where id = v_uid
           and not exists (select 1 from public.profiles q where q.id <> v_uid and lower(q.username) = lower(v_cacc));
        v_name := v_cacc;
      exception when unique_violation then
        null;
      end;
    end if;

    insert into public.invite_logs (code, server, account_id, used_by, used_name, used_account, created_by, note)
    values (v_code, v_srv, v_cacc, v_uid, v_name, v_mail, v_cby, v_note);
    delete from public.invite_codes where code = v_code and server = v_srv;
    return jsonb_build_object('ok', true, 'account_id', v_cacc);
  end if;

  return jsonb_build_object('ok', false, 'reason', 'unknown_action');
end;
$$;

grant execute on function public.hb_invite_admin(text, text, text, text, text, text) to anon, authenticated;
