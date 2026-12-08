-- ===========================================================================
-- 20261208030000_catalogo_3_niveis.sql
-- RASCUNHO. NÃO aplicada em banco real. Não publicar antes do ajuste dos Termos (cláusula 3.7).
-- Spec: docs/spec-catalogo-3-niveis.md. Categoria (8) -> Serviço (51, em public.categorias) -> Item (266).
-- Escreve DADOS além de criar estrutura: reaproveita 9 linhas (mesmo slug), cria 42 serviços, inativa as
-- antigas (nada é apagado), copia vínculos de profissionais, move recorrências não canceladas e SÓ os pedidos
-- não encerrados sem orçamento enviado/aceito e sem contrato (os demais ficam na categoria antiga, com o
-- prazo de garantia de antes). pedidos.categoria_id é imutável: o gatilho pedidos_proteger é desligado só dentro desta
-- transação e religado antes do commit. Estado anterior em privado.catalogo3n_estado (usado pelo rollback).
-- Os dados só rodam uma vez (marca em privado.catalogo3n_estado); reaplicar não muda nada.
-- Aborta se houver categoria ativa fora do mapeamento com profissional, pedido aberto ou recorrência.
-- Todos os serviços e itens entram LIGADOS (decisão final do João, 08/12). exige_registro marca o serviço
-- Consultoria jurídica e 7 itens: o app avisa que pode exigir registro e que o Trato não o confere.
-- Gerada a partir da planilha "Lista de serviços enxuta.xlsx" (abas Serviços e Mapeamento).
-- Rollback: supabase/rollback/20261208030000_catalogo_3_niveis_rollback.sql
-- ===========================================================================
begin;

create table if not exists public.categoria_grupos (
  id            uuid primary key default gen_random_uuid(),
  nome          text not null unique check (length(btrim(nome)) > 0),
  slug          text not null unique,
  icone         text,
  ordem         integer not null default 0 check (ordem >= 0),
  ativa         boolean not null default true,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create or replace trigger categoria_grupos_atualizado_em before update on public.categoria_grupos
  for each row execute function public.definir_atualizado_em();

alter table public.categorias
  add column if not exists grupo_id uuid references public.categoria_grupos (id) on delete restrict,
  add column if not exists aceita_presencial boolean not null default true,
  add column if not exists exige_registro boolean not null default false;
create index if not exists categorias_grupo_idx on public.categorias (grupo_id, ordem);

create table if not exists public.categoria_itens (
  id            uuid primary key default gen_random_uuid(),
  categoria_id  uuid not null references public.categorias (id) on delete restrict,
  nome          text not null check (length(btrim(nome)) > 0),
  ordem         integer not null default 0 check (ordem >= 0),
  ativo         boolean not null default true,
  exige_registro boolean not null default false,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (categoria_id, nome)
);
create or replace trigger categoria_itens_atualizado_em before update on public.categoria_itens
  for each row execute function public.definir_atualizado_em();

create table if not exists public.pedido_itens (
  pedido_id uuid not null references public.pedidos (id) on delete cascade,
  item_id   uuid not null references public.categoria_itens (id) on delete restrict,
  criado_em timestamptz not null default now(),
  primary key (pedido_id, item_id)
);
create index if not exists pedido_itens_item_idx on public.pedido_itens (item_id);

create table if not exists public.profissional_grupos (
  profissional_id uuid not null references public.perfis_profissional (usuario_id) on delete restrict,
  grupo_id        uuid not null references public.categoria_grupos (id) on delete restrict,
  criado_em       timestamptz not null default now(),
  primary key (profissional_id, grupo_id)
);
create index if not exists profissional_grupos_grupo_idx on public.profissional_grupos (grupo_id);

create table if not exists public.categoria_mapeamento (
  antiga_id uuid primary key references public.categorias (id) on delete cascade,
  nova_id   uuid not null references public.categorias (id) on delete cascade
);
create index if not exists categoria_mapeamento_nova_idx on public.categoria_mapeamento (nova_id);

alter table public.categoria_grupos     enable row level security;
alter table public.categoria_itens      enable row level security;
alter table public.pedido_itens         enable row level security;
alter table public.profissional_grupos  enable row level security;
alter table public.categoria_mapeamento enable row level security;
revoke all on public.categoria_grupos, public.categoria_itens, public.pedido_itens,
  public.profissional_grupos, public.categoria_mapeamento from public, anon, authenticated, service_role;
grant select, insert, update, delete on public.categoria_grupos, public.categoria_itens to service_role;
grant select, insert, delete on public.pedido_itens, public.profissional_grupos to service_role;
grant select on public.categoria_mapeamento to service_role;

create table if not exists privado.catalogo3n_estado (
  tipo  text not null,
  id1   uuid not null,
  id2   uuid not null default '00000000-0000-0000-0000-000000000000',
  dados jsonb,
  primary key (tipo, id1, id2)
);
alter table privado.catalogo3n_estado enable row level security;
revoke all on privado.catalogo3n_estado from public, anon, authenticated, service_role;

-- Item precisa ser do serviço do pedido.
create or replace function public.pedido_itens_validar() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not exists (select 1 from public.pedidos p
                   join public.categoria_itens i on i.categoria_id = p.categoria_id
                  where p.id = new.pedido_id and i.id = new.item_id) then
    raise exception 'item_de_outro_servico' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from public.categoria_itens i where i.id = new.item_id and i.ativo) then
    raise exception 'item_inativo' using errcode = 'check_violation';
  end if;
  return new;
end $$;
revoke all on function public.pedido_itens_validar() from public, anon, authenticated;
grant execute on function public.pedido_itens_validar() to service_role;
create or replace trigger pedido_itens_validar before insert or update on public.pedido_itens
  for each row execute function public.pedido_itens_validar();

do $dados$
declare
  v_nulo constant uuid := '00000000-0000-0000-0000-000000000000';
  c record;
  v_id uuid;
  v_presos text;
begin
  if exists (select 1 from privado.catalogo3n_estado where tipo = 'aplicada') then
    raise notice 'Dados do catálogo já carregados: nada alterado';
    return;
  end if;

  create temp table t_serv (ordem int, grupo text, nome text, slug text, remoto boolean, presencial boolean,
    reaproveita boolean) on commit drop;
  insert into t_serv values
  (1, 'casa-e-reparos', 'Diarista e limpeza', 'diarista-e-limpeza', false, true, false),
  (2, 'casa-e-reparos', 'Lavanderia e passadoria', 'lavanderia-e-passadoria', false, true, false),
  (3, 'casa-e-reparos', 'Marido de aluguel', 'marido-de-aluguel', false, true, false),
  (4, 'casa-e-reparos', 'Pintor', 'pintor', false, true, false),
  (5, 'casa-e-reparos', 'Eletricista', 'eletricista', false, true, true),
  (6, 'casa-e-reparos', 'Encanador', 'encanador', false, true, true),
  (7, 'casa-e-reparos', 'Ar-condicionado', 'ar-condicionado', false, true, true),
  (8, 'casa-e-reparos', 'Chaveiro', 'chaveiro', false, true, true),
  (9, 'casa-e-reparos', 'Pedreiro e acabamento', 'pedreiro-e-acabamento', false, true, false),
  (10, 'casa-e-reparos', 'Marceneiro e estofador', 'marceneiro-e-estofador', false, true, false),
  (11, 'casa-e-reparos', 'Vidraceiro', 'vidraceiro', false, true, true),
  (12, 'casa-e-reparos', 'Serralheiro', 'serralheria', false, true, true),
  (13, 'casa-e-reparos', 'Câmeras, alarmes e interfone', 'cameras-alarmes-e-interfone', false, true, false),
  (14, 'casa-e-reparos', 'Jardineiro e paisagista', 'jardineiro-e-paisagista', false, true, false),
  (15, 'casa-e-reparos', 'Mudança e frete', 'mudanca-frete', false, true, true),
  (16, 'casa-e-reparos', 'Personal organizer', 'personal-organizer', false, true, true),
  (17, 'casa-e-reparos', 'Costureira', 'costureira', false, true, false),
  (18, 'casa-e-reparos', 'Sapateiro', 'sapateiro', false, true, false),
  (19, 'casa-e-reparos', 'Conserto e montagem de bicicletas e ergométricos', 'conserto-e-montagem-de-bicicletas-e-ergometricos', false, true, false),
  (20, 'casa-e-reparos', 'Decoração de interiores', 'decoracao-de-interiores', false, true, false),
  (21, 'beleza', 'Beleza e estilo', 'beleza-e-estilo', false, true, false),
  (22, 'eventos', 'Organização e decoração de eventos', 'organizacao-e-decoracao-de-eventos', false, true, false),
  (23, 'eventos', 'Fotógrafo e filmagem', 'fotografo-e-filmagem', false, true, false),
  (24, 'eventos', 'DJ e música ao vivo', 'dj-e-musica-ao-vivo', false, true, false),
  (25, 'digital-e-criacao', 'Designer gráfico', 'designer-grafico', true, false, false),
  (26, 'digital-e-criacao', 'Criação de sites', 'criacao-de-sites', true, false, true),
  (27, 'digital-e-criacao', 'Edição de vídeo, foto e áudio', 'edicao-de-video-foto-e-audio', true, false, false),
  (28, 'digital-e-criacao', 'Redator e revisor', 'redator-e-revisor', true, false, false),
  (29, 'aulas', 'Professor particular escolar', 'professor-particular-escolar', true, true, false),
  (30, 'aulas', 'Professor de idiomas', 'professor-de-idiomas', true, true, false),
  (31, 'aulas', 'Professor de música', 'professor-de-musica', true, true, false),
  (32, 'aulas', 'Professor de artes e hobbies', 'professor-de-artes-e-hobbies', true, true, false),
  (33, 'aulas', 'Professor de culinária e confeitaria', 'professor-de-culinaria-e-confeitaria', true, true, false),
  (34, 'aulas', 'Professor de tecnologia', 'professor-de-tecnologia', true, true, false),
  (35, 'aulas', 'Professor de comunicação', 'professor-de-comunicacao', true, true, false),
  (36, 'automoveis', 'Mecânico de carros', 'mecanico-de-carros', false, true, false),
  (37, 'automoveis', 'Mecânico de motos', 'mecanico-de-motos', false, true, false),
  (38, 'automoveis', 'Auto elétrica', 'auto-eletrica', false, true, false),
  (39, 'automoveis', 'Funilaria e pintura automotiva', 'funilaria-e-pintura-automotiva', false, true, false),
  (40, 'automoveis', 'Borracheiro e socorro mecânico', 'borracheiro-e-socorro-mecanico', false, true, false),
  (41, 'automoveis', 'Estética automotiva', 'estetica-automotiva', false, true, false),
  (42, 'automoveis', 'Som, insulfilm e acessórios automotivos', 'som-insulfilm-e-acessorios-automotivos', false, true, false),
  (43, 'consultoria', 'Consultoria financeira e contábil', 'consultoria-financeira-e-contabil', true, true, false),
  (44, 'consultoria', 'Consultoria jurídica', 'consultoria-juridica', true, true, false),
  (45, 'consultoria', 'Consultoria empresarial', 'consultoria-empresarial', true, true, false),
  (46, 'consultoria', 'Consultoria de marketing e redes sociais', 'consultoria-de-marketing-e-redes-sociais', true, true, false),
  (47, 'consultoria', 'Consultoria de carreira', 'consultoria-de-carreira', true, true, false),
  (48, 'assistencia-tecnica', 'Assistência técnica de celulares e tablets', 'assistencia-tecnica-de-celulares-e-tablets', false, true, false),
  (49, 'assistencia-tecnica', 'Assistência técnica de informática', 'assistencia-tecnica-de-informatica', false, true, false),
  (50, 'assistencia-tecnica', 'Assistência técnica de eletrodomésticos', 'assistencia-tecnica-de-eletrodomesticos', false, true, false),
  (51, 'assistencia-tecnica', 'Assistência técnica de TV e eletrônicos', 'assistencia-tecnica-de-tv-e-eletronicos', false, true, false);
  create temp table t_mapa (antiga text primary key, nova text) on commit drop;
  insert into t_mapa values
  ('limpeza-residencial', 'diarista-e-limpeza'),
  ('montagem-de-moveis', 'marido-de-aluguel'),
  ('pintura-interna', 'pintor'),
  ('eletricista', 'eletricista'),
  ('encanador', 'encanador'),
  ('reparos-gerais', 'marido-de-aluguel'),
  ('ar-condicionado', 'ar-condicionado'),
  ('eletrodomesticos', 'marido-de-aluguel'),
  ('chaveiro', 'chaveiro'),
  ('jardinagem', 'jardineiro-e-paisagista'),
  ('diarista', 'diarista-e-limpeza'),
  ('marcenaria', 'marceneiro-e-estofador'),
  ('vidraceiro', 'vidraceiro'),
  ('serralheria', 'serralheria'),
  ('gesso-drywall', 'pedreiro-e-acabamento'),
  ('pisos-revestimentos', 'pedreiro-e-acabamento'),
  ('impermeabilizacao', 'pedreiro-e-acabamento'),
  ('cameras-seguranca', 'cameras-alarmes-e-interfone'),
  ('informatica-redes', 'assistencia-tecnica-de-informatica'),
  ('mudanca-frete', 'mudanca-frete'),
  ('cortinas-persianas', 'decoracao-de-interiores'),
  ('limpeza-especial', 'diarista-e-limpeza'),
  ('consultoria-de-imagem-e-estilo', 'beleza-e-estilo'),
  ('personal-organizer', 'personal-organizer'),
  ('aulas-de-matematica', 'professor-particular-escolar'),
  ('aulas-de-portugues-e-redacao', 'professor-particular-escolar'),
  ('aulas-de-ingles', 'professor-de-idiomas'),
  ('aulas-de-espanhol', 'professor-de-idiomas'),
  ('aulas-de-frances', 'professor-de-idiomas'),
  ('aulas-de-alemao', 'professor-de-idiomas'),
  ('aulas-de-italiano', 'professor-de-idiomas'),
  ('aulas-de-libras', 'professor-de-idiomas'),
  ('preparacao-para-vestibular-e-enem', 'professor-particular-escolar'),
  ('preparacao-para-concursos', 'professor-particular-escolar'),
  ('aulas-de-violao', 'professor-de-musica'),
  ('aulas-de-piano-e-teclado', 'professor-de-musica'),
  ('aulas-de-bateria-e-percussao', 'professor-de-musica'),
  ('aulas-de-canto', 'professor-de-musica'),
  ('aulas-de-flauta-e-instrumentos-de-sopro', 'professor-de-musica'),
  ('aulas-de-desenho-e-pintura', 'professor-de-artes-e-hobbies'),
  ('aulas-de-artesanato', 'professor-de-artes-e-hobbies'),
  ('aulas-de-culinaria', 'professor-de-culinaria-e-confeitaria'),
  ('aulas-de-confeitaria', 'professor-de-culinaria-e-confeitaria'),
  ('aulas-de-xadrez', 'professor-de-artes-e-hobbies'),
  ('aulas-de-informatica-basica', 'professor-de-tecnologia'),
  ('aulas-de-programacao-para-iniciantes', 'professor-de-tecnologia'),
  ('aulas-de-fotografia', 'professor-de-tecnologia'),
  ('aulas-de-edicao-de-video', 'professor-de-tecnologia'),
  ('aulas-de-costura', 'professor-de-artes-e-hobbies'),
  ('aulas-de-trico-e-croche', 'professor-de-artes-e-hobbies'),
  ('criacao-de-sites', 'criacao-de-sites'),
  ('design-grafico', 'designer-grafico'),
  ('criacao-de-logotipos', 'designer-grafico'),
  ('edicao-de-videos', 'edicao-de-video-foto-e-audio'),
  ('redacao-e-revisao-de-textos', 'redator-e-revisor'),
  ('assessoria-de-decoracao-de-ambientes', 'decoracao-de-interiores'),
  ('projeto-de-iluminacao-residencial', 'decoracao-de-interiores'),
  ('planejamento-de-mudanca-checklist-e-agenda', 'mudanca-frete'),
  ('organizacao-de-agenda-e-rotina', 'personal-organizer'),
  ('coach-de-produtividade-e-estudos', 'professor-particular-escolar'),
  ('mentoria-de-estudos', 'professor-particular-escolar'),
  ('preparacao-para-entrevistas-de-emprego', 'professor-de-comunicacao'),
  ('aulas-de-oratoria-e-fala-em-publico', 'professor-de-comunicacao'),
  ('criacao-de-apresentacoes', 'designer-grafico'),
  ('edicao-de-fotos', 'edicao-de-video-foto-e-audio'),
  ('aulas-de-excel-e-planilhas', 'professor-de-tecnologia'),
  ('aulas-de-japones', 'professor-de-idiomas'),
  ('aulas-de-mandarim', 'professor-de-idiomas'),
  ('aulas-de-fisica', 'professor-particular-escolar'),
  ('aulas-de-quimica', 'professor-particular-escolar'),
  ('aulas-de-biologia', 'professor-particular-escolar'),
  ('aulas-de-historia-e-geografia', 'professor-particular-escolar'),
  ('aulas-de-leitura-e-interpretacao-de-textos', 'professor-particular-escolar'),
  ('aulas-de-ingles-para-viagens', 'professor-de-idiomas'),
  ('aulas-de-ilustracao-digital', 'professor-de-artes-e-hobbies'),
  ('aulas-de-marketing-digital', 'professor-de-tecnologia'),
  ('aulas-de-teoria-musical', 'professor-de-musica'),
  ('aulas-de-ukulele', 'professor-de-musica'),
  ('formatacao-de-trabalhos-academicos-abnt', 'redator-e-revisor'),
  ('revisao-de-tcc-e-artigos', 'redator-e-revisor'),
  ('criacao-de-posts-e-artes-para-redes-sociais', 'designer-grafico'),
  ('aulas-de-design-grafico', 'professor-de-tecnologia'),
  ('aulas-de-edicao-de-fotos', 'professor-de-tecnologia'),
  ('aulas-de-organizacao-e-planejamento-de-estudos', 'professor-particular-escolar'),
  ('aulas-de-hebraico', 'professor-de-idiomas'),
  ('aulas-de-grego', 'professor-de-idiomas'),
  ('aulas-de-turco', 'professor-de-idiomas'),
  ('aulas-de-escrita-criativa', 'professor-de-comunicacao'),
  ('aulas-de-leitura-dinamica', 'professor-particular-escolar'),
  ('aulas-de-tecnicas-de-estudo', 'professor-particular-escolar'),
  ('aulas-de-mapas-mentais', 'professor-particular-escolar'),
  ('aulas-de-teoria-das-cores', 'professor-de-tecnologia'),
  ('aulas-de-lettering', 'professor-de-artes-e-hobbies'),
  ('aulas-de-storytelling', 'professor-de-comunicacao'),
  ('aulas-de-roteiro-para-videos', 'professor-de-comunicacao'),
  ('aulas-de-vocabulario-e-pronuncia-em-ingles', 'professor-de-idiomas'),
  ('criacao-de-e-books-e-diagramacao', 'designer-grafico'),
  ('criacao-de-papelaria-digital-cartoes-e-certificados', 'designer-grafico'),
  ('criacao-de-wallpapers-e-artes-digitais', 'designer-grafico'),
  ('criacao-de-resumos-e-mapas-de-estudo', 'professor-particular-escolar'),
  ('aulas-de-coreano', 'professor-de-idiomas'),
  ('aulas-de-russo', 'professor-de-idiomas'),
  ('aulas-de-arabe', 'professor-de-idiomas'),
  ('aulas-de-ingles-para-negocios', 'professor-de-idiomas'),
  ('aulas-de-ingles-para-conversacao', 'professor-de-idiomas'),
  ('aulas-de-espanhol-para-viagens', 'professor-de-idiomas'),
  ('aulas-de-redacao-para-o-enem', 'professor-particular-escolar'),
  ('aulas-de-geometria', 'professor-particular-escolar'),
  ('aulas-de-estatistica', 'professor-particular-escolar'),
  ('aulas-de-logica-e-raciocinio', 'professor-particular-escolar'),
  ('aulas-de-gramatica', 'professor-particular-escolar'),
  ('aulas-de-literatura', 'professor-particular-escolar'),
  ('aulas-de-filosofia-e-sociologia', 'professor-particular-escolar'),
  ('aulas-de-guitarra', 'professor-de-musica'),
  ('aulas-de-baixo', 'professor-de-musica'),
  ('aulas-de-violino', 'professor-de-musica'),
  ('aulas-de-producao-musical', 'professor-de-musica'),
  ('aulas-de-composicao-e-letras', 'professor-de-musica'),
  ('aulas-de-modelagem-3d', 'professor-de-tecnologia'),
  ('aulas-de-web-design', 'professor-de-tecnologia'),
  ('aulas-de-html-e-css', 'professor-de-tecnologia'),
  ('aulas-de-python', 'professor-de-tecnologia'),
  ('aulas-de-logica-de-programacao', 'professor-de-tecnologia'),
  ('aulas-de-powerpoint-e-apresentacoes', 'professor-de-tecnologia'),
  ('aulas-de-aquarela', 'professor-de-artes-e-hobbies'),
  ('aulas-de-caligrafia', 'professor-de-artes-e-hobbies'),
  ('aulas-de-origami', 'professor-de-artes-e-hobbies'),
  ('criacao-de-ilustracoes', 'designer-grafico'),
  ('criacao-de-identidade-visual', 'designer-grafico'),
  ('criacao-de-convites-digitais', 'designer-grafico'),
  ('criacao-de-infograficos', 'designer-grafico'),
  ('roteiros-e-textos-criativos', 'redator-e-revisor'),
  ('redacao-de-discursos-e-textos-para-eventos', 'redator-e-revisor'),
  ('edicao-de-audio-e-podcasts', 'edicao-de-video-foto-e-audio'),
  ('locucao-e-narracao-de-videos', 'edicao-de-video-foto-e-audio'),
  ('limpeza-de-tapetes', 'diarista-e-limpeza'),
  ('limpeza-de-colchao', 'diarista-e-limpeza'),
  ('limpeza-de-cortinas', 'diarista-e-limpeza'),
  ('limpeza-de-garagem-e-quintal', 'diarista-e-limpeza'),
  ('lavagem-de-carpete-automotivo', 'estetica-automotiva'),
  ('lavagem-de-carros-a-domicilio', 'estetica-automotiva'),
  ('polimento-e-cristalizacao-de-pisos', 'pedreiro-e-acabamento'),
  ('passadeira', 'lavanderia-e-passadoria'),
  ('lavanderia-e-lavagem-de-roupas', 'lavanderia-e-passadoria'),
  ('costura-e-ajustes-de-roupas', 'costureira'),
  ('bordado-e-customizacao', 'costureira'),
  ('organizacao-de-armarios-e-closets', 'personal-organizer'),
  ('troca-de-torneiras-e-misturadores', 'encanador'),
  ('troca-de-sifoes-e-flexiveis', 'encanador'),
  ('reparo-de-descarga-e-caixa-acoplada', 'encanador'),
  ('desentupimento-de-pias-e-ralos', 'encanador'),
  ('instalacao-de-vasos-sanitarios', 'encanador'),
  ('reparo-de-vazamentos-em-torneiras', 'encanador'),
  ('calafetagem-e-vedacao-de-silicone', 'marido-de-aluguel'),
  ('ajuste-de-portas-e-janelas', 'marido-de-aluguel'),
  ('instalacao-de-portas-e-batentes', 'marido-de-aluguel'),
  ('instalacao-de-portas-de-correr', 'marido-de-aluguel'),
  ('instalacao-de-prateleiras-e-nichos', 'marido-de-aluguel'),
  ('instalacao-de-suportes-e-ganchos', 'marido-de-aluguel'),
  ('reparo-de-cadeiras-e-estofados', 'marceneiro-e-estofador'),
  ('reforma-de-sofas', 'marceneiro-e-estofador'),
  ('reforma-de-colchoes', 'marceneiro-e-estofador'),
  ('lixamento-e-verniz-de-moveis', 'marceneiro-e-estofador'),
  ('lixamento-e-raspagem-de-assoalho', 'pedreiro-e-acabamento'),
  ('aplicacao-de-sinteco-e-verniz-em-piso', 'pedreiro-e-acabamento'),
  ('instalacao-de-piso-laminado', 'pedreiro-e-acabamento'),
  ('instalacao-de-piso-vinilico', 'pedreiro-e-acabamento'),
  ('instalacao-de-rodapes', 'pedreiro-e-acabamento'),
  ('reparo-de-rejunte', 'pedreiro-e-acabamento'),
  ('pintura-de-portoes-e-grades', 'pintor'),
  ('pintura-de-moveis', 'pintor'),
  ('pintura-decorativa-e-texturas', 'pintor'),
  ('aplicacao-de-papel-de-parede', 'pintor'),
  ('aplicacao-de-adesivos-e-vinil-decorativo', 'pintor'),
  ('massa-corrida-e-acabamento', 'pintor'),
  ('desmontagem-de-moveis', 'marido-de-aluguel'),
  ('montagem-de-bicicletas-e-ergometricos', 'conserto-e-montagem-de-bicicletas-e-ergometricos'),
  ('jardinagem-de-manutencao-mensal', 'jardineiro-e-paisagista'),
  ('paisagismo-residencial', 'jardineiro-e-paisagista'),
  ('montagem-de-hortas-em-casa', 'jardineiro-e-paisagista'),
  ('plantio-e-transplante-de-mudas', 'jardineiro-e-paisagista'),
  ('adubacao-e-cuidado-de-gramados', 'jardineiro-e-paisagista'),
  ('lavagem-de-calcadas-e-areas-externas', 'diarista-e-limpeza'),
  ('cuidados-com-orquideas-e-plantas-ornamentais', 'jardineiro-e-paisagista'),
  ('maquiagem-social', 'beleza-e-estilo'),
  ('maquiagem-para-noivas', 'beleza-e-estilo'),
  ('penteados-para-festas', 'beleza-e-estilo'),
  ('fotografia-de-produtos', 'fotografo-e-filmagem'),
  ('reparo-de-bicicletas', 'conserto-e-montagem-de-bicicletas-e-ergometricos'),
  ('conserto-de-calcados', 'sapateiro'),
  ('fotografo-de-eventos', 'fotografo-e-filmagem'),
  ('filmagem-de-eventos', 'fotografo-e-filmagem'),
  ('dj-para-festas', 'dj-e-musica-ao-vivo'),
  ('musica-ao-vivo-para-eventos', 'dj-e-musica-ao-vivo'),
  ('decoracao-de-festas', 'organizacao-e-decoracao-de-eventos'),
  ('cerimonialista', 'organizacao-e-decoracao-de-eventos'),
  ('convites-e-lembrancinhas-personalizadas', 'organizacao-e-decoracao-de-eventos'),
  ('embalagem-para-mudanca', 'mudanca-frete'),
  ('organizacao-de-eventos-pequenos', 'organizacao-e-decoracao-de-eventos'),
  ('servico-de-lavagem-de-tenis', 'sapateiro');

  insert into public.categoria_grupos (nome, slug, ordem) values
  ('Casa e reparos', 'casa-e-reparos', 1),
  ('Beleza', 'beleza', 2),
  ('Eventos', 'eventos', 3),
  ('Digital e criação', 'digital-e-criacao', 4),
  ('Aulas', 'aulas', 5),
  ('Automóveis', 'automoveis', 6),
  ('Consultoria', 'consultoria', 7),
  ('Assistência técnica', 'assistencia-tecnica', 8)
  on conflict (slug) do nothing;

  -- Estado anterior de toda categoria que pode mudar.
  insert into privado.catalogo3n_estado (tipo, id1, dados)
  select 'categoria', x.id, jsonb_build_object('nome', x.nome, 'ordem', x.ordem, 'ativa', x.ativa,
         'aceita_remoto', x.aceita_remoto)
    from public.categorias x;

  -- Os 51 serviços. Garantia do serviço novo = a MENOR entre as antigas agrupadas (ou 30 dias), para
  -- ninguém já cadastrado ter prazo aumentado sem aceitar; o mínimo legal é aplicado pelo backend.
  -- As 9 linhas reaproveitadas mantêm o próprio prazo.
  -- exclusividade desligada se alguma antiga agrupada a desligava.
  for c in
    select s.*, g.id as grupo_id,
           coalesce(min(a.garantia_retrabalho_dias), 30) as garantia,
           coalesce(bool_and(a.permite_exclusividade), true) as exclusividade
      from t_serv s
      join public.categoria_grupos g on g.slug = s.grupo
      left join t_mapa m on m.nova = s.slug
      left join public.categorias a on a.slug = m.antiga
     group by s.ordem, s.grupo, s.nome, s.slug, s.remoto, s.presencial, s.reaproveita, g.id
     order by s.ordem
  loop
    select id into v_id from public.categorias where slug = c.slug;
    if v_id is null then
      insert into public.categorias (nome, slug, ordem, ativa, garantia_retrabalho_dias, aceita_remoto,
             aceita_presencial, permite_exclusividade, grupo_id)
      values (c.nome, c.slug, c.ordem, true, c.garantia, c.remoto, c.presencial, c.exclusividade, c.grupo_id)
      returning id into v_id;
      insert into privado.catalogo3n_estado (tipo, id1) values ('categoria_nova', v_id);
      insert into public.categoria_perguntas (categoria_id, texto, tipo, opcoes, obrigatoria, ordem) values
        (v_id, 'Descreva o que precisa ser feito.', 'texto', null, true, 1),
        (v_id, 'Qual é o tipo de imóvel?', 'escolha_unica', '["Apartamento","Casa","Comércio pequeno"]'::jsonb, true, 2),
        (v_id, 'O serviço é urgente (hoje ou amanhã)?', 'sim_nao', null, false, 3),
        (v_id, 'O serviço envolve obra estrutural ou instalação de gás?', 'sim_nao', null, true, 99);
    elsif c.reaproveita
       -- sobra de um rollback anterior (serviço novo já usado ficou inativo): reaproveita
       or exists (select 1 from public.categorias x where x.id = v_id and x.nome = c.nome and not x.ativa) then
      update public.categorias set nome = c.nome, ordem = c.ordem, ativa = true, aceita_remoto = c.remoto,
             aceita_presencial = c.presencial, grupo_id = c.grupo_id where id = v_id;
    else
      raise exception 'Já existe categoria com o slug % e ela não é para reaproveitar', c.slug;
    end if;
  end loop;

  insert into public.categoria_itens (categoria_id, nome, ordem)
  select s.id, i.nome, i.ordem
    from (values
  ('diarista-e-limpeza', 'casa', 1),
  ('diarista-e-limpeza', 'estofados', 2),
  ('diarista-e-limpeza', 'tapetes', 3),
  ('diarista-e-limpeza', 'colchões', 4),
  ('diarista-e-limpeza', 'cortinas', 5),
  ('diarista-e-limpeza', 'caixa d''água', 6),
  ('diarista-e-limpeza', 'áreas externas', 7),
  ('lavanderia-e-passadoria', 'lavagem', 1),
  ('lavanderia-e-passadoria', 'secagem', 2),
  ('lavanderia-e-passadoria', 'passadoria de roupas', 3),
  ('marido-de-aluguel', 'montagem de móveis', 1),
  ('marido-de-aluguel', 'prateleiras', 2),
  ('marido-de-aluguel', 'suportes', 3),
  ('marido-de-aluguel', 'portas', 4),
  ('marido-de-aluguel', 'janelas', 5),
  ('marido-de-aluguel', 'vedação com silicone', 6),
  ('marido-de-aluguel', 'eletrodomésticos', 7),
  ('pintor', 'paredes', 1),
  ('pintor', 'móveis', 2),
  ('pintor', 'portões', 3),
  ('pintor', 'texturas', 4),
  ('pintor', 'papel de parede', 5),
  ('pintor', 'adesivos', 6),
  ('eletricista', 'tomadas', 1),
  ('eletricista', 'interruptores', 2),
  ('eletricista', 'chuveiro', 3),
  ('eletricista', 'disjuntores', 4),
  ('eletricista', 'quadro de luz', 5),
  ('eletricista', 'iluminação', 6),
  ('eletricista', 'instalação de ventiladores', 7),
  ('encanador', 'torneiras', 1),
  ('encanador', 'sifões', 2),
  ('encanador', 'descargas', 3),
  ('encanador', 'desentupimento', 4),
  ('encanador', 'vazamentos', 5),
  ('encanador', 'instalação de vasos sanitários', 6),
  ('ar-condicionado', 'instalação', 1),
  ('ar-condicionado', 'limpeza', 2),
  ('ar-condicionado', 'manutenção', 3),
  ('ar-condicionado', 'recarga de gás', 4),
  ('chaveiro', 'abertura de portas', 1),
  ('chaveiro', 'cópia de chaves', 2),
  ('chaveiro', 'troca de fechaduras', 3),
  ('chaveiro', 'fechaduras digitais', 4),
  ('pedreiro-e-acabamento', 'pisos', 1),
  ('pedreiro-e-acabamento', 'revestimentos', 2),
  ('pedreiro-e-acabamento', 'gesso', 3),
  ('pedreiro-e-acabamento', 'drywall', 4),
  ('pedreiro-e-acabamento', 'impermeabilização', 5),
  ('marceneiro-e-estofador', 'móveis sob medida', 1),
  ('marceneiro-e-estofador', 'restauração de móveis', 2),
  ('marceneiro-e-estofador', 'reforma de sofás', 3),
  ('marceneiro-e-estofador', 'reforma de colchões', 4),
  ('vidraceiro', 'box', 1),
  ('vidraceiro', 'espelhos', 2),
  ('vidraceiro', 'janelas de vidro', 3),
  ('serralheria', 'portões', 1),
  ('serralheria', 'grades', 2),
  ('serralheria', 'estruturas metálicas', 3),
  ('cameras-alarmes-e-interfone', 'câmeras', 1),
  ('cameras-alarmes-e-interfone', 'alarmes', 2),
  ('cameras-alarmes-e-interfone', 'interfones', 3),
  ('cameras-alarmes-e-interfone', 'cercas elétricas', 4),
  ('jardineiro-e-paisagista', 'manutenção mensal', 1),
  ('jardineiro-e-paisagista', 'poda', 2),
  ('jardineiro-e-paisagista', 'plantio', 3),
  ('jardineiro-e-paisagista', 'gramados', 4),
  ('jardineiro-e-paisagista', 'hortas', 5),
  ('jardineiro-e-paisagista', 'paisagismo', 6),
  ('mudanca-frete', 'frete', 1),
  ('mudanca-frete', 'carreto', 2),
  ('mudanca-frete', 'embalagem', 3),
  ('mudanca-frete', 'planejamento de mudança', 4),
  ('personal-organizer', 'casa', 1),
  ('personal-organizer', 'armários', 2),
  ('personal-organizer', 'closets', 3),
  ('personal-organizer', 'agenda', 4),
  ('personal-organizer', 'rotina', 5),
  ('costureira', 'ajustes', 1),
  ('costureira', 'consertos', 2),
  ('costureira', 'bordado', 3),
  ('sapateiro', 'conserto de calçados', 1),
  ('sapateiro', 'lavagem de calçados', 2),
  ('conserto-e-montagem-de-bicicletas-e-ergometricos', 'revisão', 1),
  ('conserto-e-montagem-de-bicicletas-e-ergometricos', 'troca de peças', 2),
  ('conserto-e-montagem-de-bicicletas-e-ergometricos', 'regulagem', 3),
  ('conserto-e-montagem-de-bicicletas-e-ergometricos', 'montagem', 4),
  ('decoracao-de-interiores', 'projeto', 1),
  ('decoracao-de-interiores', 'iluminação', 2),
  ('decoracao-de-interiores', 'cortinas', 3),
  ('decoracao-de-interiores', 'persianas', 4),
  ('beleza-e-estilo', 'maquiagem', 1),
  ('beleza-e-estilo', 'penteados', 2),
  ('beleza-e-estilo', 'consultoria de imagem', 3),
  ('organizacao-e-decoracao-de-eventos', 'cerimonial', 1),
  ('organizacao-e-decoracao-de-eventos', 'festas', 2),
  ('organizacao-e-decoracao-de-eventos', 'lembrancinhas', 3),
  ('fotografo-e-filmagem', 'eventos', 1),
  ('fotografo-e-filmagem', 'produtos', 2),
  ('dj-e-musica-ao-vivo', 'DJ', 1),
  ('dj-e-musica-ao-vivo', 'banda', 2),
  ('dj-e-musica-ao-vivo', 'voz e violão', 3),
  ('dj-e-musica-ao-vivo', 'som para festas', 4),
  ('designer-grafico', 'logos', 1),
  ('designer-grafico', 'identidade visual', 2),
  ('designer-grafico', 'posts', 3),
  ('designer-grafico', 'convites', 4),
  ('designer-grafico', 'ilustrações', 5),
  ('designer-grafico', 'infográficos', 6),
  ('designer-grafico', 'e-books', 7),
  ('designer-grafico', 'apresentações', 8),
  ('criacao-de-sites', 'sites institucionais', 1),
  ('criacao-de-sites', 'lojas virtuais', 2),
  ('criacao-de-sites', 'landing pages', 3),
  ('edicao-de-video-foto-e-audio', 'vídeo', 1),
  ('edicao-de-video-foto-e-audio', 'foto', 2),
  ('edicao-de-video-foto-e-audio', 'áudio', 3),
  ('edicao-de-video-foto-e-audio', 'podcasts', 4),
  ('edicao-de-video-foto-e-audio', 'locução', 5),
  ('redator-e-revisor', 'textos', 1),
  ('redator-e-revisor', 'roteiros', 2),
  ('redator-e-revisor', 'discursos', 3),
  ('redator-e-revisor', 'TCC', 4),
  ('redator-e-revisor', 'ABNT', 5),
  ('professor-particular-escolar', 'matemática', 1),
  ('professor-particular-escolar', 'português', 2),
  ('professor-particular-escolar', 'redação', 3),
  ('professor-particular-escolar', 'gramática', 4),
  ('professor-particular-escolar', 'literatura', 5),
  ('professor-particular-escolar', 'interpretação de texto', 6),
  ('professor-particular-escolar', 'física', 7),
  ('professor-particular-escolar', 'química', 8),
  ('professor-particular-escolar', 'biologia', 9),
  ('professor-particular-escolar', 'história', 10),
  ('professor-particular-escolar', 'geografia', 11),
  ('professor-particular-escolar', 'filosofia', 12),
  ('professor-particular-escolar', 'sociologia', 13),
  ('professor-particular-escolar', 'geometria', 14),
  ('professor-particular-escolar', 'estatística', 15),
  ('professor-particular-escolar', 'lógica', 16),
  ('professor-particular-escolar', 'vestibular', 17),
  ('professor-particular-escolar', 'Enem', 18),
  ('professor-particular-escolar', 'concursos', 19),
  ('professor-particular-escolar', 'mentoria de estudos', 20),
  ('professor-particular-escolar', 'técnicas de estudo', 21),
  ('professor-particular-escolar', 'mapas mentais', 22),
  ('professor-particular-escolar', 'leitura dinâmica', 23),
  ('professor-particular-escolar', 'produtividade', 24),
  ('professor-de-idiomas', 'inglês', 1),
  ('professor-de-idiomas', 'espanhol', 2),
  ('professor-de-idiomas', 'francês', 3),
  ('professor-de-idiomas', 'alemão', 4),
  ('professor-de-idiomas', 'italiano', 5),
  ('professor-de-idiomas', 'japonês', 6),
  ('professor-de-idiomas', 'mandarim', 7),
  ('professor-de-idiomas', 'coreano', 8),
  ('professor-de-idiomas', 'russo', 9),
  ('professor-de-idiomas', 'árabe', 10),
  ('professor-de-idiomas', 'hebraico', 11),
  ('professor-de-idiomas', 'grego', 12),
  ('professor-de-idiomas', 'turco', 13),
  ('professor-de-idiomas', 'libras', 14),
  ('professor-de-musica', 'violão', 1),
  ('professor-de-musica', 'guitarra', 2),
  ('professor-de-musica', 'baixo', 3),
  ('professor-de-musica', 'ukulele', 4),
  ('professor-de-musica', 'violino', 5),
  ('professor-de-musica', 'piano', 6),
  ('professor-de-musica', 'teclado', 7),
  ('professor-de-musica', 'bateria', 8),
  ('professor-de-musica', 'percussão', 9),
  ('professor-de-musica', 'instrumentos de sopro', 10),
  ('professor-de-musica', 'canto', 11),
  ('professor-de-musica', 'teoria musical', 12),
  ('professor-de-musica', 'composição', 13),
  ('professor-de-musica', 'produção musical', 14),
  ('professor-de-artes-e-hobbies', 'desenho', 1),
  ('professor-de-artes-e-hobbies', 'pintura', 2),
  ('professor-de-artes-e-hobbies', 'aquarela', 3),
  ('professor-de-artes-e-hobbies', 'ilustração', 4),
  ('professor-de-artes-e-hobbies', 'artesanato', 5),
  ('professor-de-artes-e-hobbies', 'origami', 6),
  ('professor-de-artes-e-hobbies', 'lettering', 7),
  ('professor-de-artes-e-hobbies', 'caligrafia', 8),
  ('professor-de-artes-e-hobbies', 'tricô', 9),
  ('professor-de-artes-e-hobbies', 'crochê', 10),
  ('professor-de-artes-e-hobbies', 'costura', 11),
  ('professor-de-artes-e-hobbies', 'xadrez', 12),
  ('professor-de-culinaria-e-confeitaria', 'culinária do dia a dia', 1),
  ('professor-de-culinaria-e-confeitaria', 'bolos', 2),
  ('professor-de-culinaria-e-confeitaria', 'doces', 3),
  ('professor-de-culinaria-e-confeitaria', 'confeitaria', 4),
  ('professor-de-tecnologia', 'informática', 1),
  ('professor-de-tecnologia', 'Excel', 2),
  ('professor-de-tecnologia', 'PowerPoint', 3),
  ('professor-de-tecnologia', 'programação', 4),
  ('professor-de-tecnologia', 'design', 5),
  ('professor-de-tecnologia', 'fotografia', 6),
  ('professor-de-tecnologia', 'edição', 7),
  ('professor-de-tecnologia', 'modelagem 3D', 8),
  ('professor-de-tecnologia', 'marketing digital', 9),
  ('professor-de-comunicacao', 'oratória', 1),
  ('professor-de-comunicacao', 'escrita criativa', 2),
  ('professor-de-comunicacao', 'storytelling', 3),
  ('professor-de-comunicacao', 'roteiro', 4),
  ('professor-de-comunicacao', 'preparação para entrevistas', 5),
  ('mecanico-de-carros', 'revisão', 1),
  ('mecanico-de-carros', 'troca de óleo', 2),
  ('mecanico-de-carros', 'motor', 3),
  ('mecanico-de-carros', 'freios', 4),
  ('mecanico-de-carros', 'suspensão', 5),
  ('mecanico-de-motos', 'revisão', 1),
  ('mecanico-de-motos', 'motor', 2),
  ('mecanico-de-motos', 'freios', 3),
  ('mecanico-de-motos', 'relação', 4),
  ('auto-eletrica', 'bateria', 1),
  ('auto-eletrica', 'alternador', 2),
  ('auto-eletrica', 'injeção eletrônica', 3),
  ('auto-eletrica', 'ar-condicionado automotivo', 4),
  ('funilaria-e-pintura-automotiva', 'amassados', 1),
  ('funilaria-e-pintura-automotiva', 'martelinho de ouro', 2),
  ('funilaria-e-pintura-automotiva', 'pintura', 3),
  ('borracheiro-e-socorro-mecanico', 'pneus', 1),
  ('borracheiro-e-socorro-mecanico', 'alinhamento', 2),
  ('borracheiro-e-socorro-mecanico', 'balanceamento', 3),
  ('borracheiro-e-socorro-mecanico', 'guincho', 4),
  ('estetica-automotiva', 'lavagem a domicílio', 1),
  ('estetica-automotiva', 'polimento', 2),
  ('estetica-automotiva', 'higienização interna', 3),
  ('estetica-automotiva', 'vitrificação', 4),
  ('som-insulfilm-e-acessorios-automotivos', 'som', 1),
  ('som-insulfilm-e-acessorios-automotivos', 'alarme', 2),
  ('som-insulfilm-e-acessorios-automotivos', 'insulfilm', 3),
  ('som-insulfilm-e-acessorios-automotivos', 'acessórios', 4),
  ('consultoria-financeira-e-contabil', 'finanças pessoais', 1),
  ('consultoria-financeira-e-contabil', 'MEI', 2),
  ('consultoria-financeira-e-contabil', 'imposto de renda', 3),
  ('consultoria-juridica', 'contratos', 1),
  ('consultoria-juridica', 'direito do consumidor', 2),
  ('consultoria-juridica', 'trabalhista', 3),
  ('consultoria-juridica', 'família', 4),
  ('consultoria-empresarial', 'abertura de empresa', 1),
  ('consultoria-empresarial', 'gestão', 2),
  ('consultoria-empresarial', 'plano de negócios', 3),
  ('consultoria-de-marketing-e-redes-sociais', 'gestão de redes', 1),
  ('consultoria-de-marketing-e-redes-sociais', 'tráfego pago', 2),
  ('consultoria-de-marketing-e-redes-sociais', 'estratégia', 3),
  ('consultoria-de-carreira', 'currículo', 1),
  ('consultoria-de-carreira', 'LinkedIn', 2),
  ('consultoria-de-carreira', 'recolocação', 3),
  ('assistencia-tecnica-de-celulares-e-tablets', 'troca de tela', 1),
  ('assistencia-tecnica-de-celulares-e-tablets', 'bateria', 2),
  ('assistencia-tecnica-de-celulares-e-tablets', 'conectores', 3),
  ('assistencia-tecnica-de-informatica', 'computadores', 1),
  ('assistencia-tecnica-de-informatica', 'notebooks', 2),
  ('assistencia-tecnica-de-informatica', 'impressoras', 3),
  ('assistencia-tecnica-de-informatica', 'formatação', 4),
  ('assistencia-tecnica-de-informatica', 'redes Wi-Fi', 5),
  ('assistencia-tecnica-de-eletrodomesticos', 'geladeira', 1),
  ('assistencia-tecnica-de-eletrodomesticos', 'máquina de lavar', 2),
  ('assistencia-tecnica-de-eletrodomesticos', 'fogão', 3),
  ('assistencia-tecnica-de-eletrodomesticos', 'micro-ondas', 4),
  ('assistencia-tecnica-de-tv-e-eletronicos', 'TV', 1),
  ('assistencia-tecnica-de-tv-e-eletronicos', 'som', 2),
  ('assistencia-tecnica-de-tv-e-eletronicos', 'videogames', 3),
  ('assistencia-tecnica-de-tv-e-eletronicos', 'pequenos eletrônicos', 4)
    ) as i(slug, nome, ordem)
    join public.categorias s on s.slug = i.slug
  on conflict (categoria_id, nome) do nothing;

  -- Podem exigir registro profissional (só marca; continuam ativos).
  update public.categorias set exige_registro = true where slug = 'consultoria-juridica';
  update public.categoria_itens i set exige_registro = true
    from public.categorias s,
         (values ('consultoria-financeira-e-contabil', 'imposto de renda'),
                 ('consultoria-financeira-e-contabil', 'MEI'),
                 ('ar-condicionado', 'recarga de gás'),
                 ('eletricista', 'disjuntores'),
                 ('eletricista', 'quadro de luz'),
                 ('cameras-alarmes-e-interfone', 'cercas elétricas'),
                 ('serralheria', 'estruturas metálicas')) as r(slug, nome)
   where s.slug = r.slug and i.categoria_id = s.id and i.nome = r.nome;

  insert into public.categoria_mapeamento (antiga_id, nova_id)
  select a.id, n.id from t_mapa m
    join public.categorias a on a.slug = m.antiga
    join public.categorias n on n.slug = m.nova;

  -- Categoria ativa fora do catálogo novo e do mapeamento: só segue se ninguém a usa.
  select string_agg(x.slug, ', ') into v_presos
    from public.categorias x
   where x.ativa and x.grupo_id is null
     and not exists (select 1 from public.categoria_mapeamento m where m.antiga_id = x.id)
     and (exists (select 1 from public.profissional_categorias pc where pc.categoria_id = x.id)
       or exists (select 1 from public.pedidos p where p.categoria_id = x.id
                   and p.status not in ('concluido', 'cancelado'))
       or exists (select 1 from public.recorrencias r where r.categoria_id = x.id and r.status <> 'cancelada'));
  if v_presos is not null then
    raise exception 'Categorias ativas em uso e sem mapeamento: %', v_presos;
  end if;

  -- Profissionais: ganham o serviço novo correspondente (não o grupo inteiro). Suspenso só se todos
  -- os vínculos antigos daquele serviço estavam suspensos. Os vínculos antigos ficam.
  with novos as (
    insert into public.profissional_categorias (profissional_id, categoria_id, suspensa_em)
    select pc.profissional_id, m.nova_id,
           case when bool_or(pc.suspensa_em is null) then null else min(pc.suspensa_em) end
      from public.profissional_categorias pc
      join public.categoria_mapeamento m on m.antiga_id = pc.categoria_id and m.nova_id <> m.antiga_id
     group by pc.profissional_id, m.nova_id
    on conflict (profissional_id, categoria_id) do nothing
    returning profissional_id, categoria_id
  )
  insert into privado.catalogo3n_estado (tipo, id1, id2)
  select 'vinculo', profissional_id, categoria_id from novos;

  -- Pedidos não encerrados em que nada foi combinado ainda (sem orçamento enviado/aceito e sem contrato).
  insert into privado.catalogo3n_estado (tipo, id1, id2, dados)
  select 'pedido', p.id, v_nulo, jsonb_build_object('de', p.categoria_id, 'para', m.nova_id)
    from public.pedidos p
    join public.categoria_mapeamento m on m.antiga_id = p.categoria_id and m.nova_id <> m.antiga_id
   where p.status not in ('concluido', 'cancelado')
     and not exists (select 1 from public.orcamentos o
                      where o.pedido_id = p.id and o.status in ('enviado', 'aceito'))
     and not exists (select 1 from public.contratos k where k.pedido_id = p.id);
  alter table public.pedidos disable trigger pedidos_proteger;
  update public.pedidos p set categoria_id = (e.dados ->> 'para')::uuid
    from privado.catalogo3n_estado e where e.tipo = 'pedido' and e.id1 = p.id;
  alter table public.pedidos enable trigger pedidos_proteger;

  -- Recorrências não canceladas (geram pedidos novos).
  insert into privado.catalogo3n_estado (tipo, id1, dados)
  select 'recorrencia', r.id, jsonb_build_object('de', r.categoria_id, 'para', m.nova_id)
    from public.recorrencias r
    join public.categoria_mapeamento m on m.antiga_id = r.categoria_id and m.nova_id <> m.antiga_id
   where r.status <> 'cancelada';
  update public.recorrencias r set categoria_id = (e.dados ->> 'para')::uuid
    from privado.catalogo3n_estado e where e.tipo = 'recorrencia' and e.id1 = r.id;

  -- Antigas ficam inativas (nada é apagado).
  update public.categorias set ativa = false where ativa and grupo_id is null;

  insert into privado.catalogo3n_estado (tipo, id1) values ('aplicada', v_nulo);

  if (select count(*) from public.categorias where ativa) <> 51
     or (select count(*) from public.categorias where exige_registro) <> 1
     or (select count(*) from public.categoria_itens where exige_registro) <> 7
     or (select count(*) from public.categoria_itens) <> 266
     or (select count(*) from public.categoria_grupos) <> 8 then
    raise exception 'Contagem final diferente de 8 categorias, 51 serviços, 266 itens e 1+7 com exige_registro';
  end if;
end $dados$;

-- Serviço criado ou reativado depois num grupo entra para quem marcou o grupo.
create or replace function public.vincular_servico_ao_grupo() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.ativa and new.grupo_id is not null then
    insert into public.profissional_categorias (profissional_id, categoria_id)
    select g.profissional_id, new.id from public.profissional_grupos g where g.grupo_id = new.grupo_id
    on conflict (profissional_id, categoria_id) do nothing;
  end if;
  return new;
end $$;
revoke all on function public.vincular_servico_ao_grupo() from public, anon, authenticated;
grant execute on function public.vincular_servico_ao_grupo() to service_role;
create or replace trigger categorias_vincular_grupo after insert or update of grupo_id, ativa on public.categorias
  for each row execute function public.vincular_servico_ao_grupo();

commit;
