-- ===========================================================================
-- 20261206130000_categorias_200_ativas.sql
-- RASCUNHO (BANCO-200-CATEGORIAS). NÃO aplicada em banco real (OK do João só para código local).
-- Fecha o catálogo em EXATAMENTE 200 categorias ativas (OK do João em 06/12/2026):
--  1) marca como inativa a categoria '[TESTE] Desenvolvimento de software' (update ativa=false,
--     sem DELETE; pedidos e vínculos continuam intactos). Ela não conta nas 200.
--  2) insere, em ordem, as categorias candidatas abaixo que ainda não existem (on conflict (slug)
--     do nothing) até a contagem de ativas chegar a 200. Se o banco já tiver mais de 200 ativas,
--     a migration para com erro (não desativa nada por conta própria).
--  Escopo do piloto (baixo risco): nenhuma candidata envolve cuidado de pessoas (crianças, idosos, saúde),
--  transporte de passageiros ou entrega, estética invasiva ou massagem, alimento preparado/vendido
--  (licença sanitária), serviço elétrico, trabalho em altura, corte/vidro, gás, estrutura ou animais.
--  O mesmo teste de palavras do seed_categorias_completas.sql roda aqui. Cada nova recebe as 4
--  perguntas padrão, garantia de 30 dias e ordem a partir de 1000 (marca usada pelo rollback).
--  O limite de categorias por profissional NÃO muda. Categorias que se entregam à distância entram com aceita_remoto = true (>= 50 das 200); as demais ficam false.
--  Depende de 20261029025430, 20261113120000 e 20261128011500.
-- Rollback: supabase/rollback/20261206130000_categorias_200_ativas_rollback.sql
-- ===========================================================================
begin;

do $$
declare
  c record;
  v_id uuid;
  v_ativas integer;
begin
  update public.categorias set ativa = false
   where nome = '[TESTE] Desenvolvimento de software' and ativa;

  select count(*) into v_ativas from public.categorias where ativa;
  if v_ativas > 200 then
    raise exception 'O catálogo já tem % categorias ativas (mais que 200); nada foi inserido', v_ativas;
  end if;

  for c in
    select * from (values
      (1000, 'Consultoria de imagem e estilo', 'consultoria-de-imagem-e-estilo', true),
      (1001, 'Personal organizer', 'personal-organizer', true),
      (1002, 'Aulas de reforço escolar', 'aulas-de-reforco-escolar', true),
      (1003, 'Aulas de matemática', 'aulas-de-matematica', true),
      (1004, 'Aulas de português e redação', 'aulas-de-portugues-e-redacao', true),
      (1005, 'Aulas de inglês', 'aulas-de-ingles', true),
      (1006, 'Aulas de espanhol', 'aulas-de-espanhol', true),
      (1007, 'Aulas de francês', 'aulas-de-frances', true),
      (1008, 'Aulas de alemão', 'aulas-de-alemao', true),
      (1009, 'Aulas de italiano', 'aulas-de-italiano', true),
      (1010, 'Aulas de libras', 'aulas-de-libras', true),
      (1011, 'Preparação para vestibular e Enem', 'preparacao-para-vestibular-e-enem', true),
      (1012, 'Preparação para concursos', 'preparacao-para-concursos', true),
      (1013, 'Aulas de violão', 'aulas-de-violao', true),
      (1014, 'Aulas de piano e teclado', 'aulas-de-piano-e-teclado', true),
      (1015, 'Aulas de bateria e percussão', 'aulas-de-bateria-e-percussao', true),
      (1016, 'Aulas de canto', 'aulas-de-canto', true),
      (1017, 'Aulas de flauta e instrumentos de sopro', 'aulas-de-flauta-e-instrumentos-de-sopro', true),
      (1018, 'Aulas de desenho e pintura', 'aulas-de-desenho-e-pintura', true),
      (1019, 'Aulas de artesanato', 'aulas-de-artesanato', true),
      (1020, 'Aulas de culinária', 'aulas-de-culinaria', true),
      (1021, 'Aulas de confeitaria', 'aulas-de-confeitaria', true),
      (1022, 'Aulas de xadrez', 'aulas-de-xadrez', true),
      (1023, 'Aulas de informática básica', 'aulas-de-informatica-basica', true),
      (1024, 'Aulas de programação para iniciantes', 'aulas-de-programacao-para-iniciantes', true),
      (1025, 'Aulas de fotografia', 'aulas-de-fotografia', true),
      (1026, 'Aulas de edição de vídeo', 'aulas-de-edicao-de-video', true),
      (1027, 'Aulas de costura', 'aulas-de-costura', true),
      (1028, 'Aulas de tricô e crochê', 'aulas-de-trico-e-croche', true),
      (1029, 'Remoção de vírus e limpeza de computadores', 'remocao-de-virus-e-limpeza-de-computadores', true),
      (1030, 'Recuperação de arquivos e backup', 'recuperacao-de-arquivos-e-backup', true),
      (1031, 'Configuração de smart TV e streaming', 'configuracao-de-smart-tv-e-streaming', true),
      (1032, 'Configuração de assistentes de voz', 'configuracao-de-assistentes-de-voz', true),
      (1033, 'Criação de sites', 'criacao-de-sites', true),
      (1034, 'Criação de lojas virtuais', 'criacao-de-lojas-virtuais', true),
      (1035, 'Design gráfico', 'design-grafico', true),
      (1036, 'Criação de logotipos', 'criacao-de-logotipos', true),
      (1037, 'Edição de vídeos', 'edicao-de-videos', true),
      (1038, 'Gestão de redes sociais', 'gestao-de-redes-sociais', true),
      (1039, 'Digitação e formatação de documentos', 'digitacao-e-formatacao-de-documentos', true),
      (1040, 'Tradução e revisão de textos', 'traducao-e-revisao-de-textos', true),
      (1041, 'Redação e revisão de textos', 'redacao-e-revisao-de-textos', true),
      (1042, 'Planilhas e organização financeira', 'planilhas-e-organizacao-financeira', true),
      (1043, 'Assessoria de decoração de ambientes', 'assessoria-de-decoracao-de-ambientes', true),
      (1044, 'Projeto de iluminação residencial', 'projeto-de-iluminacao-residencial', true),
      (1045, 'Orientação de carreira e currículo', 'orientacao-de-carreira-e-curriculo', true),
      (1046, 'Revisão de currículo e perfil profissional', 'revisao-de-curriculo-e-perfil-profissional', true),
      (1047, 'Organização de finanças pessoais (planilha e orçamento)', 'organizacao-de-financas-pessoais-planilha-e-orcamento', true),
      (1048, 'Planejamento de mudança (checklist e agenda)', 'planejamento-de-mudanca-checklist-e-agenda', true),
      (1049, 'Organização de agenda e rotina', 'organizacao-de-agenda-e-rotina', true),
      (1050, 'Coach de produtividade e estudos', 'coach-de-produtividade-e-estudos', true),
      (1051, 'Mentoria de estudos', 'mentoria-de-estudos', true),
      (1052, 'Preparação para entrevistas de emprego', 'preparacao-para-entrevistas-de-emprego', true),
      (1053, 'Aulas de oratória e fala em público', 'aulas-de-oratoria-e-fala-em-publico', true),
      (1054, 'Legendagem e transcrição de áudio', 'legendagem-e-transcricao-de-audio', true),
      (1055, 'Criação de apresentações', 'criacao-de-apresentacoes', true),
      (1056, 'Assistente virtual', 'assistente-virtual', true),
      (1057, 'Edição de fotos', 'edicao-de-fotos', true),
      (1058, 'Aulas de Excel e planilhas', 'aulas-de-excel-e-planilhas', true),
      (1059, 'Suporte técnico de informática passo a passo', 'suporte-tecnico-de-informatica-passo-a-passo', true),
      (1060, 'Aulas de japonês', 'aulas-de-japones', true),
      (1061, 'Aulas de mandarim', 'aulas-de-mandarim', true),
      (1062, 'Aulas de física', 'aulas-de-fisica', true),
      (1063, 'Aulas de química', 'aulas-de-quimica', true),
      (1064, 'Aulas de biologia', 'aulas-de-biologia', true),
      (1065, 'Aulas de história e geografia', 'aulas-de-historia-e-geografia', true),
      (1066, 'Aulas de alfabetização', 'aulas-de-alfabetizacao', true),
      (1067, 'Aulas de leitura e interpretação de textos', 'aulas-de-leitura-e-interpretacao-de-textos', true),
      (1068, 'Aulas de inglês para viagens', 'aulas-de-ingles-para-viagens', true),
      (1069, 'Aulas de ilustração digital', 'aulas-de-ilustracao-digital', true),
      (1070, 'Aulas de marketing digital', 'aulas-de-marketing-digital', true),
      (1071, 'Aulas de teoria musical', 'aulas-de-teoria-musical', true),
      (1072, 'Aulas de ukulele', 'aulas-de-ukulele', true),
      (1073, 'Formatação de trabalhos acadêmicos (ABNT)', 'formatacao-de-trabalhos-academicos-abnt', true),
      (1074, 'Revisão de TCC e artigos', 'revisao-de-tcc-e-artigos', true),
      (1075, 'Criação de currículo visual', 'criacao-de-curriculo-visual', true),
      (1076, 'Criação de posts e artes para redes sociais', 'criacao-de-posts-e-artes-para-redes-sociais', true),
      (1077, 'Aulas de design gráfico', 'aulas-de-design-grafico', true),
      (1078, 'Aulas de edição de fotos', 'aulas-de-edicao-de-fotos', true),
      (1079, 'Aulas de organização e planejamento de estudos', 'aulas-de-organizacao-e-planejamento-de-estudos', true),
      (1080, 'Limpeza pós-obra', 'limpeza-pos-obra', false),
      (1081, 'Limpeza de tapetes', 'limpeza-de-tapetes', false),
      (1082, 'Limpeza de colchão', 'limpeza-de-colchao', false),
      (1083, 'Limpeza de cortinas', 'limpeza-de-cortinas', false),
      (1084, 'Limpeza de garagem e quintal', 'limpeza-de-garagem-e-quintal', false),
      (1085, 'Limpeza de condomínio (áreas comuns)', 'limpeza-de-condominio-areas-comuns', false),
      (1086, 'Limpeza de escritório', 'limpeza-de-escritorio', false),
      (1087, 'Limpeza de loja pequena', 'limpeza-de-loja-pequena', false),
      (1088, 'Limpeza de mudança (imóvel vazio)', 'limpeza-de-mudanca-imovel-vazio', false),
      (1089, 'Lavagem de carpete automotivo', 'lavagem-de-carpete-automotivo', false),
      (1090, 'Lavagem de carros a domicílio', 'lavagem-de-carros-a-domicilio', false),
      (1091, 'Polimento e cristalização de pisos', 'polimento-e-cristalizacao-de-pisos', false),
      (1092, 'Passadeira', 'passadeira', false),
      (1093, 'Lavanderia e lavagem de roupas', 'lavanderia-e-lavagem-de-roupas', false),
      (1094, 'Costura e ajustes de roupas', 'costura-e-ajustes-de-roupas', false),
      (1095, 'Bordado e customização', 'bordado-e-customizacao', false),
      (1096, 'Organização de armários e closets', 'organizacao-de-armarios-e-closets', false),
      (1097, 'Organização de mudança (desencaixotar)', 'organizacao-de-mudanca-desencaixotar', false),
      (1098, 'Faxina de manutenção semanal', 'faxina-de-manutencao-semanal', false),
      (1099, 'Cuidador de plantas durante viagens', 'cuidador-de-plantas-durante-viagens', false),
      (1100, 'Instalação de ponto de rede e internet', 'instalacao-de-ponto-de-rede-e-internet', false),
      (1101, 'Troca de torneiras e misturadores', 'troca-de-torneiras-e-misturadores', false),
      (1102, 'Troca de sifões e flexíveis', 'troca-de-sifoes-e-flexiveis', false),
      (1103, 'Reparo de descarga e caixa acoplada', 'reparo-de-descarga-e-caixa-acoplada', false),
      (1104, 'Desentupimento de pias e ralos', 'desentupimento-de-pias-e-ralos', false),
      (1105, 'Instalação de vasos sanitários', 'instalacao-de-vasos-sanitarios', false),
      (1106, 'Reparo de vazamentos em torneiras', 'reparo-de-vazamentos-em-torneiras', false),
      (1107, 'Calafetagem e vedação de silicone', 'calafetagem-e-vedacao-de-silicone', false),
      (1108, 'Ajuste de portas e janelas', 'ajuste-de-portas-e-janelas', false),
      (1109, 'Instalação de portas e batentes', 'instalacao-de-portas-e-batentes', false),
      (1110, 'Instalação de portas de correr', 'instalacao-de-portas-de-correr', false),
      (1111, 'Instalação de prateleiras e nichos', 'instalacao-de-prateleiras-e-nichos', false),
      (1112, 'Instalação de suportes e ganchos', 'instalacao-de-suportes-e-ganchos', false),
      (1113, 'Reparo de cadeiras e estofados', 'reparo-de-cadeiras-e-estofados', false),
      (1114, 'Reforma de sofás', 'reforma-de-sofas', false),
      (1115, 'Reforma de colchões', 'reforma-de-colchoes', false),
      (1116, 'Tapeçaria e estofaria', 'tapecaria-e-estofaria', false),
      (1117, 'Restauração de móveis', 'restauracao-de-moveis', false),
      (1118, 'Lixamento e verniz de móveis', 'lixamento-e-verniz-de-moveis', false),
      (1119, 'Lixamento e raspagem de assoalho', 'lixamento-e-raspagem-de-assoalho', false),
      (1120, 'Aplicação de sinteco e verniz em piso', 'aplicacao-de-sinteco-e-verniz-em-piso', false),
      (1121, 'Instalação de piso laminado', 'instalacao-de-piso-laminado', false),
      (1122, 'Instalação de piso vinílico', 'instalacao-de-piso-vinilico', false),
      (1123, 'Instalação de rodapés', 'instalacao-de-rodapes', false),
      (1124, 'Reparo de rejunte', 'reparo-de-rejunte', false),
      (1125, 'Pintura de portões e grades', 'pintura-de-portoes-e-grades', false),
      (1126, 'Pintura de móveis', 'pintura-de-moveis', false),
      (1127, 'Pintura decorativa e texturas', 'pintura-decorativa-e-texturas', false),
      (1128, 'Aplicação de grafiato e textura', 'aplicacao-de-grafiato-e-textura', false),
      (1129, 'Aplicação de papel de parede', 'aplicacao-de-papel-de-parede', false),
      (1130, 'Aplicação de adesivos e vinil decorativo', 'aplicacao-de-adesivos-e-vinil-decorativo', false),
      (1131, 'Massa corrida e acabamento', 'massa-corrida-e-acabamento', false),
      (1132, 'Desmontagem de móveis', 'desmontagem-de-moveis', false),
      (1133, 'Montagem de bicicletas e ergométricos', 'montagem-de-bicicletas-e-ergometricos', false),
      (1134, 'Jardinagem de manutenção mensal', 'jardinagem-de-manutencao-mensal', false),
      (1135, 'Paisagismo residencial', 'paisagismo-residencial', false),
      (1136, 'Montagem de hortas em casa', 'montagem-de-hortas-em-casa', false),
      (1137, 'Plantio e transplante de mudas', 'plantio-e-transplante-de-mudas', false),
      (1138, 'Adubação e cuidado de gramados', 'adubacao-e-cuidado-de-gramados', false),
      (1139, 'Lavagem de calçadas e áreas externas', 'lavagem-de-calcadas-e-areas-externas', false),
      (1140, 'Cuidados com orquídeas e plantas ornamentais', 'cuidados-com-orquideas-e-plantas-ornamentais', false),
      (1141, 'Maquiagem social', 'maquiagem-social', false),
      (1142, 'Maquiagem para noivas', 'maquiagem-para-noivas', false),
      (1143, 'Penteados para festas', 'penteados-para-festas', false),
      (1144, 'Formatação de computadores', 'formatacao-de-computadores', false),
      (1145, 'Manutenção de notebooks', 'manutencao-de-notebooks', false),
      (1146, 'Configuração de roteadores e Wi-Fi', 'configuracao-de-roteadores-e-wi-fi', false),
      (1147, 'Instalação de impressoras', 'instalacao-de-impressoras', false),
      (1148, 'Fotografia de produtos', 'fotografia-de-produtos', false),
      (1149, 'Reparo de bicicletas', 'reparo-de-bicicletas', false),
      (1150, 'Conserto de calçados', 'conserto-de-calcados', false),
      (1151, 'Fotógrafo de eventos', 'fotografo-de-eventos', false),
      (1152, 'Fotógrafo de família e ensaios', 'fotografo-de-familia-e-ensaios', false),
      (1153, 'Filmagem de eventos', 'filmagem-de-eventos', false),
      (1154, 'DJ para festas', 'dj-para-festas', false),
      (1155, 'Música ao vivo para eventos', 'musica-ao-vivo-para-eventos', false),
      (1156, 'Decoração de festas', 'decoracao-de-festas', false),
      (1157, 'Cerimonialista', 'cerimonialista', false),
      (1158, 'Convites e lembrancinhas personalizadas', 'convites-e-lembrancinhas-personalizadas', false),
      (1159, 'Embalagem para mudança', 'embalagem-para-mudanca', false),
      (1160, 'Personal shopper', 'personal-shopper', false),
      (1161, 'Organização de documentos pessoais', 'organizacao-de-documentos-pessoais', false),
      (1162, 'Alfaiataria e barras', 'alfaiataria-e-barras', false),
      (1163, 'Organização de eventos pequenos', 'organizacao-de-eventos-pequenos', false),
      (1164, 'Serviço de lavagem de tênis', 'servico-de-lavagem-de-tenis', false),
      (1165, 'Lavagem de bolsas e acessórios', 'lavagem-de-bolsas-e-acessorios', false),
      (1166, 'Organização de despensa', 'organizacao-de-despensa', false),
      (1167, 'Organização de brinquedos e quarto infantil', 'organizacao-de-brinquedos-e-quarto-infantil', false),
      (1168, 'Home staging (preparação para venda)', 'home-staging-preparacao-para-venda', false),
      (1169, 'Montagem de quadro de avisos e murais', 'montagem-de-quadro-de-avisos-e-murais', false),
      (1170, 'Limpeza interna de geladeira', 'limpeza-interna-de-geladeira', false),
      (1171, 'Pendurar quadros e porta-retratos', 'pendurar-quadros-e-porta-retratos', false),
      (1172, 'Limpeza de forno e micro-ondas', 'limpeza-de-forno-e-micro-ondas', false),
      (1173, 'Limpeza de armários de cozinha', 'limpeza-de-armarios-de-cozinha', false),
      (1174, 'Limpeza de banheiro (faxina pesada)', 'limpeza-de-banheiro-faxina-pesada', false),
      (1175, 'Organização de guarda-roupa por estação', 'organizacao-de-guarda-roupa-por-estacao', false),
      (1176, 'Organização de escritório em casa', 'organizacao-de-escritorio-em-casa', false),
      (1177, 'Embrulho de presentes', 'embrulho-de-presentes', false),
      (1178, 'Pintura de portas internas', 'pintura-de-portas-internas', false),
      (1179, 'Pintura de rodapés e batentes', 'pintura-de-rodapes-e-batentes', false),
      (1180, 'Pintura de murais artísticos', 'pintura-de-murais-artisticos', false),
      (1181, 'Customização de camisetas', 'customizacao-de-camisetas', false),
      (1182, 'Reforma de bolsas e mochilas', 'reforma-de-bolsas-e-mochilas', false),
      (1183, 'Troca de zíper e botões', 'troca-de-ziper-e-botoes', false),
      (1184, 'Confecção de cortinas sob medida', 'confeccao-de-cortinas-sob-medida', false),
      (1185, 'Capas de almofada e costura decorativa', 'capas-de-almofada-e-costura-decorativa', false),
      (1186, 'Reparos em roupas', 'reparos-em-roupas', false),
      (1187, 'Restauração de fotos impressas (digitalização)', 'restauracao-de-fotos-impressas-digitalizacao', false),
      (1188, 'Digitalização de documentos e fotos', 'digitalizacao-de-documentos-e-fotos', false),
      (1189, 'Encadernação de trabalhos', 'encadernacao-de-trabalhos', false),
      (1190, 'Montagem de álbuns e porta-retratos', 'montagem-de-albuns-e-porta-retratos', false),
      (1191, 'Limpeza de tênis e calçados', 'limpeza-de-tenis-e-calcados', false),
      (1192, 'Organização de sapatos e acessórios', 'organizacao-de-sapatos-e-acessorios', false),
      (1193, 'Organização de livros e estantes', 'organizacao-de-livros-e-estantes', false),
      (1194, 'Organização de documentos e arquivos domésticos (papel)', 'organizacao-de-documentos-e-arquivos-domesticos-papel', false),
      (1195, 'Limpeza de tapetes de banheiro e capachos', 'limpeza-de-tapetes-de-banheiro-e-capachos', false),
      (1196, 'Lavagem de roupas de cama e enxoval', 'lavagem-de-roupas-de-cama-e-enxoval', false),
      (1197, 'Passar roupas em domicílio', 'passar-roupas-em-domicilio', false),
      (1198, 'Pintura de cercas de madeira baixas', 'pintura-de-cercas-de-madeira-baixas', false),
      (1199, 'Pintura de brinquedos e artesanato', 'pintura-de-brinquedos-e-artesanato', false),
      (1200, 'Montagem de painéis de fotos e mural de recados', 'montagem-de-paineis-de-fotos-e-mural-de-recados', false),
      (1201, 'Aplicação de feltros e protetores em móveis', 'aplicacao-de-feltros-e-protetores-em-moveis', false),
      (1202, 'Restauração de livros e cadernos', 'restauracao-de-livros-e-cadernos', false),
      (1203, 'Organização de armário de produtos de limpeza', 'organizacao-de-armario-de-produtos-de-limpeza', false),
      (1204, 'Troca de capas de sofá e almofadas', 'troca-de-capas-de-sofa-e-almofadas', false),
      (1205, 'Limpeza de bicicletas', 'limpeza-de-bicicletas', false),
      (1206, 'Envernizamento de pequenos objetos de madeira', 'envernizamento-de-pequenos-objetos-de-madeira', false)
    ) as t(ordem, nome, slug, remota)
    order by ordem
  loop
    exit when v_ativas >= 200;
    if (c.nome || ' ' || c.slug) ~* '(\mg[aá]s\M|estrutur|funda[cç][aã]o|alvenaria|laje)' then
      raise exception 'Categoria "%" fora do piloto (P15)', c.nome;
    end if;
    -- já existe com o mesmo nome (sem acento/maiúscula) ou o mesmo slug: não duplica
    continue when exists (
      select 1 from public.categorias x
       where x.slug = c.slug
          or lower(translate(x.nome, 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC'))
           = lower(translate(c.nome, 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')));

    v_id := null;
    insert into public.categorias (nome, slug, ordem, ativa, garantia_retrabalho_dias, aceita_remoto)
    values (c.nome, c.slug, c.ordem, true, 30, c.remota)
    on conflict (slug) do nothing
    returning id into v_id;
    if v_id is null then continue; end if;
    v_ativas := v_ativas + 1;

    insert into public.categoria_perguntas (categoria_id, texto, tipo, opcoes, obrigatoria, ordem) values
      (v_id, 'Descreva o que precisa ser feito.', 'texto', null, true, 1),
      (v_id, 'Qual é o tipo de imóvel?', 'escolha_unica', '["Apartamento","Casa","Comércio pequeno"]'::jsonb, true, 2),
      (v_id, 'O serviço é urgente (hoje ou amanhã)?', 'sim_nao', null, false, 3),
      (v_id, 'O serviço envolve obra estrutural ou instalação de gás?', 'sim_nao', null, true, 99);
  end loop;

  select count(*) into v_ativas from public.categorias where ativa;
  if v_ativas <> 200 then
    raise exception 'Esperava 200 categorias ativas, ficou com %', v_ativas;
  end if;
end $$;

commit;
