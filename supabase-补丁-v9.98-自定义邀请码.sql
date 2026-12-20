-- v9.98：邀请码支持管理员自定义（自定义码 4~16 位 A-Z/0-9，避开学校固定码与历史用过的码）
-- 只替换 public.hb_invite_admin，其余对象不动。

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
  /* v9.98：p_code 非空 = 管理员自定义码（4~16 位 A-Z 0-9）；为空则随机 8 位 */
  if p_action = 'create' then
    if not v_admin then
      return jsonb_build_object('ok', false, 'reason', 'forbidden');
    end if;
    if v_code <> '' then
      if v_code !~ '^[A-Z0-9]{4,16}$' then
        return jsonb_build_object('ok', false, 'reason', 'bad_format');
      end if;
      if v_srv = 'huimin' and v_code = 'HMGZ2026' then
        return jsonb_build_object('ok', false, 'reason', 'reserved');
      end if;
      if exists (select 1 from public.invite_codes where code = v_code) then
        return jsonb_build_object('ok', false, 'reason', 'exists');
      end if;
      if exists (select 1 from public.invite_logs where code = v_code) then
        return jsonb_build_object('ok', false, 'reason', 'used_before');
      end if;
      v_new := v_code;
    else
      v_new := null;
      for i in 1..8 loop
        v_new := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
        exit when not exists (select 1 from public.invite_codes where code = v_new);
      end loop;
    end if;
    begin
      insert into public.invite_codes (code, server, note, created_by)
      values (v_new, v_srv, nullif(btrim(coalesce(p_note,'')),''), v_uid);
    exception when unique_violation then
      return jsonb_build_object('ok', false, 'reason', 'exists');
    end;
    return jsonb_build_object('ok', true, 'code', v_new, 'custom', (v_code <> ''));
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
