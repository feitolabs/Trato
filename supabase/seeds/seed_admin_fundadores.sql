-- =============================================================================
-- Seed: Administradores Fundadores do Trato
-- João Vitor Cardoso, Emanoel Cabral e Gabriel Victor
-- Papel: administrador; a alçada vem de public.papeis_alcada.
-- Só INCLUI quem falta. Não altera linha existente em public.usuarios nem em public.equipe:
-- membro revogado ou inativo continua assim, e status de usuário não volta para 'ativo'.
-- Pode ser executado mais de uma vez.
-- O comando `admin_cli seed-fundadores` NÃO usa este SQL.
-- PARÂMETRO obrigatório (e-mail pessoal não fica no repositório), na mesma sessão, antes do arquivo:
--   set trato.fundador_joao_email = '<e-mail do João>';
-- SENHA: nenhuma fica neste arquivo. Conta nova nasce sem senha utilizável (encrypted_password
-- vazio); a pessoa define a própria senha pelo painel do Supabase ou pela recuperação de senha.
-- =============================================================================

BEGIN;

DO $$
DECLARE
  v_joao_id   uuid;
  v_emanoel_id uuid;
  v_gabriel_id uuid;
  v_agora     timestamptz := now();
  v_tem_auth  boolean;
  v_joao_email text := lower(trim(coalesce(current_setting('trato.fundador_joao_email', true), '')));
  v_teto      bigint;
BEGIN
  IF v_joao_email = '' THEN
    RAISE EXCEPTION 'defina antes: set trato.fundador_joao_email = ''<e-mail>'';';
  END IF;

  SELECT teto_centavos INTO v_teto FROM public.papeis_alcada WHERE papel = 'administrador';
  IF v_teto IS NULL THEN
    RAISE EXCEPTION 'sem teto de administrador em public.papeis_alcada';
  END IF;

  -- Verifica se o schema auth existe (ambiente Supabase real / local)
  SELECT EXISTS(
    SELECT 1 FROM information_schema.schemata WHERE schema_name = 'auth'
  ) INTO v_tem_auth;

  -- 1. JOÃO VITOR CARDOSO
  IF v_tem_auth THEN
    SELECT id INTO v_joao_id FROM auth.users WHERE lower(email) = v_joao_email LIMIT 1;
    IF v_joao_id IS NULL THEN
      v_joao_id := gen_random_uuid();
      INSERT INTO auth.users (
        id, instance_id, email, encrypted_password, email_confirmed_at,
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
      ) VALUES (
        v_joao_id, '00000000-0000-0000-0000-000000000000', v_joao_email,
        '', v_agora,
        '{"provider":"email","providers":["email"]}', '{"nome":"João Vitor Cardoso"}',
        v_agora, v_agora, 'authenticated', 'authenticated'
      );
    END IF;
  ELSE
    v_joao_id := coalesce(v_joao_id, gen_random_uuid());
  END IF;

  -- 2. EMANOEL CABRAL
  IF v_tem_auth THEN
    SELECT id INTO v_emanoel_id FROM auth.users WHERE lower(email) = 'emanoel.cabral@trato.feitolabs.com.br' LIMIT 1;
    IF v_emanoel_id IS NULL THEN
      v_emanoel_id := gen_random_uuid();
      INSERT INTO auth.users (
        id, instance_id, email, encrypted_password, email_confirmed_at,
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
      ) VALUES (
        v_emanoel_id, '00000000-0000-0000-0000-000000000000', 'emanoel.cabral@trato.feitolabs.com.br',
        '', v_agora,
        '{"provider":"email","providers":["email"]}', '{"nome":"Emanoel Cabral"}',
        v_agora, v_agora, 'authenticated', 'authenticated'
      );
    END IF;
  ELSE
    v_emanoel_id := coalesce(v_emanoel_id, gen_random_uuid());
  END IF;

  -- 3. GABRIEL VICTOR
  IF v_tem_auth THEN
    SELECT id INTO v_gabriel_id FROM auth.users WHERE lower(email) = 'gabriel.victor@trato.feitolabs.com.br' LIMIT 1;
    IF v_gabriel_id IS NULL THEN
      v_gabriel_id := gen_random_uuid();
      INSERT INTO auth.users (
        id, instance_id, email, encrypted_password, email_confirmed_at,
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
      ) VALUES (
        v_gabriel_id, '00000000-0000-0000-0000-000000000000', 'gabriel.victor@trato.feitolabs.com.br',
        '', v_agora,
        '{"provider":"email","providers":["email"]}', '{"nome":"Gabriel Victor"}',
        v_agora, v_agora, 'authenticated', 'authenticated'
      );
    END IF;
  ELSE
    v_gabriel_id := coalesce(v_gabriel_id, gen_random_uuid());
  END IF;

  -- public.usuarios: só quem ainda não existe (status fica no padrão da tabela)
  INSERT INTO public.usuarios (id, nome, criado_em, atualizado_em)
  VALUES
    (v_joao_id, 'João Vitor Cardoso', v_agora, v_agora),
    (v_emanoel_id, 'Emanoel Cabral', v_agora, v_agora),
    (v_gabriel_id, 'Gabriel Victor', v_agora, v_agora)
  ON CONFLICT (id) DO NOTHING;

  -- public.equipe: só quem nunca esteve na equipe (não reativa nem muda alçada)
  INSERT INTO public.equipe (usuario_id, papel, alcada_centavos, criado_em)
  VALUES
    (v_joao_id, 'administrador', v_teto, v_agora),
    (v_emanoel_id, 'administrador', v_teto, v_agora),
    (v_gabriel_id, 'administrador', v_teto, v_agora)
  ON CONFLICT (usuario_id) DO NOTHING;

  RAISE NOTICE 'Seed concluído; quem já estava na equipe não mudou: João (%), Emanoel (%), Gabriel (%)',
    v_joao_id, v_emanoel_id, v_gabriel_id;
END $$;

COMMIT;

