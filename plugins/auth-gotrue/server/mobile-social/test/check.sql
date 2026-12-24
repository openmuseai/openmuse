DO $$
DECLARE
 a uuid=gen_random_uuid();b uuid=gen_random_uuid(); sid uuid=gen_random_uuid(); pid uuid=gen_random_uuid(); identity_id uuid=gen_random_uuid();
BEGIN
 INSERT INTO auth.users(id) values(a);
 INSERT INTO auth.users(id,phone_confirmed_at,phone,raw_app_meta_data) values(b,now(),'8613800000000','{"provider":"phone"}');
 INSERT INTO auth.sessions(id,user_id) values(sid,a),(pid,b);
 INSERT INTO auth.mfa_amr_claims values(sid,'oauth'),(pid,'otp');
 INSERT INTO auth.identities(id,user_id,provider) values(identity_id,a,'douyin'),(gen_random_uuid(),b,'phone');
 INSERT INTO public.af_user values(a);
 ASSERT NOT mobile_social.link_identity('douyin',sid,pid);
 INSERT INTO mobile_social.legacy_qa values(identity_id,a,b);
 ASSERT NOT mobile_social.link_identity('wechat',sid,pid);
 ASSERT NOT mobile_social.link_identity('douyin',pid,sid);
 ASSERT mobile_social.link_identity('douyin',sid,pid);
 ASSERT (select count(*)=2 from auth.identities where user_id=b);
 ASSERT (select raw_app_meta_data->>'provider'='phone' from auth.users where id=b);
 ASSERT NOT mobile_social.link_identity('douyin',sid,pid);
 ASSERT exists(select from af_user where uuid=a);
END $$;

-- A new WeChat identity can attach to a phone account which already has
-- Douyin. Stale or unverified sessions and duplicate providers cannot attach.
DO $$
DECLARE
  src uuid = gen_random_uuid();
  dst uuid = gen_random_uuid();
  ss uuid = gen_random_uuid();
  ps uuid = gen_random_uuid();
  wx uuid = gen_random_uuid();
BEGIN
  INSERT INTO auth.users(id) VALUES (src);
  INSERT INTO auth.users(id,phone,raw_app_meta_data)
    VALUES (dst,'8613900000000','{"provider":"phone"}');
  INSERT INTO auth.sessions(id,user_id) VALUES (ss,src),(ps,dst);
  INSERT INTO auth.mfa_amr_claims VALUES (ss,'oauth'),(ps,'otp');
  INSERT INTO auth.identities(id,user_id,provider) VALUES
    (wx,src,'wechat'),(gen_random_uuid(),dst,'phone'),
    (gen_random_uuid(),dst,'douyin');
  ASSERT NOT mobile_social.link_identity('wechat',ss,ps);
  UPDATE auth.users SET phone_confirmed_at=now() WHERE id=dst;
  UPDATE auth.sessions SET created_at=now()-interval '61 seconds' WHERE id=ps;
  ASSERT NOT mobile_social.link_identity('wechat',ss,ps);
  UPDATE auth.sessions SET created_at=now() WHERE id=ps;
  UPDATE auth.mfa_amr_claims SET authentication_method='password' WHERE session_id=ps;
  ASSERT NOT mobile_social.link_identity('wechat',ss,ps);
  UPDATE auth.mfa_amr_claims SET authentication_method='otp' WHERE session_id=ps;
  INSERT INTO auth.identities(id,user_id,provider) VALUES (gen_random_uuid(),dst,'wechat');
  ASSERT NOT mobile_social.link_identity('wechat',ss,ps);
  ASSERT (SELECT user_id=src FROM auth.identities WHERE id=wx);
  DELETE FROM auth.identities WHERE user_id=dst AND provider='wechat';
  ASSERT mobile_social.link_identity('wechat',ss,ps);
  ASSERT (SELECT user_id=dst FROM auth.identities WHERE id=wx);
  ASSERT (SELECT (raw_app_meta_data->'providers') @> '["phone","wechat","douyin"]'::jsonb
    FROM auth.users WHERE id=dst);
END $$;
