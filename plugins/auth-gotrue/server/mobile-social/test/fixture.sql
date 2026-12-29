CREATE SCHEMA auth;
CREATE TABLE auth.users(id uuid primary key,phone_confirmed_at timestamptz,phone text,email text,deleted_at timestamptz,is_anonymous boolean default false,banned_until timestamptz,raw_app_meta_data jsonb,updated_at timestamptz);
CREATE TABLE auth.identities(id uuid primary key,user_id uuid references auth.users, provider text, updated_at timestamptz);
CREATE TABLE auth.sessions(id uuid primary key,user_id uuid,created_at timestamptz default now(),not_after timestamptz);
CREATE TABLE public.af_user(uuid uuid);
CREATE TABLE auth.mfa_amr_claims(session_id uuid,authentication_method text);
