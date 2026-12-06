-- ===========================================================================
-- 20261206130000_categorias_200_ativas.sql
-- RASCUNHO (BANCO-200-CATEGORIAS). NÃO aplicada em banco real (OK do João só para código local).
-- Fecha o catálogo em EXATAMENTE 200 categorias ativas (OK do João em 06/12/2026):
--  1) marca como inativa a categoria '[TESTE] Desenvolvimento de software' (update ativa=false,
--     sem DELETE; pedidos e vínculos continuam intactos). Ela não conta nas 200.
--  2) insere, em ordem, as categorias candidatas abaixo que ainda não existem (on conflict (slug)
--     do nothing) até a contagem de ativas chegar a 200. Se o banco já tiver mais de 200 ativas,
--     a migration para com erro (não desativa nada por conta própria).
--  Escopo do piloto (baixo risco). Critério aplicado ao NOME do serviço pela revisão de 06/12/2026; não garante
--  como o profissional executa. Nenhuma candidata é: cuidado de pessoas (a única exceção são aulas; o acompanhamento de
--  menores por um adulto responsável é regra do app, não desta migration), saúde ou estética invasiva, transporte de passageiros ou entrega, alimento preparado ou
--  vendido, serviço elétrico, trabalho em altura, vidro, gás, obra estrutural, animais, acesso a documentos,
--  dinheiro, contas ou aparelhos com dados de terceiros, casa ou imóvel vazio, nem atividade regulada.
--  Exceções reais (confirmar com o João): (a) instalações e reparos leves de marcenaria e acabamento (prateleiras,
--  suportes, quadros, portas, pisos, rodapés) podem usar furadeira ou serra manual: todas levam a pergunta de risco
--  de obra estrutural/gás; (b) hidráulica doméstica simples (torneiras, sifões, descarga, desentupimento), sem gás;
--  (c) maquiagem e penteados envolvem contato com a pessoa atendida, sem procedimento invasivo; (d) serviços de
--  festa e evento (música, filmagem, decoração) usam o equipamento do próprio profissional.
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
      (1002, 'Aulas de matemática', 'aulas-de-matematica', true),
      (1003, 'Aulas de português e redação', 'aulas-de-portugues-e-redacao', true),
      (1004, 'Aulas de inglês', 'aulas-de-ingles', true),
      (1005, 'Aulas de espanhol', 'aulas-de-espanhol', true),
      (1006, 'Aulas de francês', 'aulas-de-frances', true),
      (1007, 'Aulas de alemão', 'aulas-de-alemao', true),
      (1008, 'Aulas de italiano', 'aulas-de-italiano', true),
      (1009, 'Aulas de libras', 'aulas-de-libras', true),
      (1010, 'Preparação para vestibular e Enem', 'preparacao-para-vestibular-e-enem', true),
      (1011, 'Preparação para concursos', 'preparacao-para-concursos', true),
      (1012, 'Aulas de violão', 'aulas-de-violao', true),
      (1013, 'Aulas de piano e teclado', 'aulas-de-piano-e-teclado', true),
      (1014, 'Aulas de bateria e percussão', 'aulas-de-bateria-e-percussao', true),
      (1015, 'Aulas de canto', 'aulas-de-canto', true),
      (1016, 'Aulas de flauta e instrumentos de sopro', 'aulas-de-flauta-e-instrumentos-de-sopro', true),
      (1017, 'Aulas de desenho e pintura', 'aulas-de-desenho-e-pintura', true),
      (1018, 'Aulas de artesanato', 'aulas-de-artesanato', true),
      (1019, 'Aulas de culinária', 'aulas-de-culinaria', true),
      (1020, 'Aulas de confeitaria', 'aulas-de-confeitaria', true),
      (1021, 'Aulas de xadrez', 'aulas-de-xadrez', true),
      (1022, 'Aulas de informática básica', 'aulas-de-informatica-basica', true),
      (1023, 'Aulas de programação para iniciantes', 'aulas-de-programacao-para-iniciantes', true),
      (1024, 'Aulas de fotografia', 'aulas-de-fotografia', true),
      (1025, 'Aulas de edição de vídeo', 'aulas-de-edicao-de-video', true),
      (1026, 'Aulas de costura', 'aulas-de-costura', true),
      (1027, 'Aulas de tricô e crochê', 'aulas-de-trico-e-croche', true),
      (1028, 'Criação de sites', 'criacao-de-sites', true),
      (1029, 'Design gráfico', 'design-grafico', true),
      (1030, 'Criação de logotipos', 'criacao-de-logotipos', true),
      (1031, 'Edição de vídeos', 'edicao-de-videos', true),
      (1032, 'Redação e revisão de textos', 'redacao-e-revisao-de-textos', true),
      (1033, 'Assessoria de decoração de ambientes', 'assessoria-de-decoracao-de-ambientes', true),
      (1034, 'Projeto de iluminação residencial', 'projeto-de-iluminacao-residencial', true),
      (1035, 'Planejamento de mudança (checklist e agenda)', 'planejamento-de-mudanca-checklist-e-agenda', true),
      (1036, 'Organização de agenda e rotina', 'organizacao-de-agenda-e-rotina', true),
      (1037, 'Coach de produtividade e estudos', 'coach-de-produtividade-e-estudos', true),
      (1038, 'Mentoria de estudos', 'mentoria-de-estudos', true),
      (1039, 'Preparação para entrevistas de emprego', 'preparacao-para-entrevistas-de-emprego', true),
      (1040, 'Aulas de oratória e fala em público', 'aulas-de-oratoria-e-fala-em-publico', true),
      (1041, 'Criação de apresentações', 'criacao-de-apresentacoes', true),
      (1042, 'Edição de fotos', 'edicao-de-fotos', true),
      (1043, 'Aulas de Excel e planilhas', 'aulas-de-excel-e-planilhas', true),
      (1044, 'Aulas de japonês', 'aulas-de-japones', true),
      (1045, 'Aulas de mandarim', 'aulas-de-mandarim', true),
      (1046, 'Aulas de física', 'aulas-de-fisica', true),
      (1047, 'Aulas de química', 'aulas-de-quimica', true),
      (1048, 'Aulas de biologia', 'aulas-de-biologia', true),
      (1049, 'Aulas de história e geografia', 'aulas-de-historia-e-geografia', true),
      (1050, 'Aulas de leitura e interpretação de textos', 'aulas-de-leitura-e-interpretacao-de-textos', true),
      (1051, 'Aulas de inglês para viagens', 'aulas-de-ingles-para-viagens', true),
      (1052, 'Aulas de ilustração digital', 'aulas-de-ilustracao-digital', true),
      (1053, 'Aulas de marketing digital', 'aulas-de-marketing-digital', true),
      (1054, 'Aulas de teoria musical', 'aulas-de-teoria-musical', true),
      (1055, 'Aulas de ukulele', 'aulas-de-ukulele', true),
      (1056, 'Formatação de trabalhos acadêmicos (ABNT)', 'formatacao-de-trabalhos-academicos-abnt', true),
      (1057, 'Revisão de TCC e artigos', 'revisao-de-tcc-e-artigos', true),
      (1058, 'Criação de posts e artes para redes sociais', 'criacao-de-posts-e-artes-para-redes-sociais', true),
      (1059, 'Aulas de design gráfico', 'aulas-de-design-grafico', true),
      (1060, 'Aulas de edição de fotos', 'aulas-de-edicao-de-fotos', true),
      (1061, 'Aulas de organização e planejamento de estudos', 'aulas-de-organizacao-e-planejamento-de-estudos', true),
      (1062, 'Aulas de hebraico', 'aulas-de-hebraico', true),
      (1063, 'Aulas de grego', 'aulas-de-grego', true),
      (1064, 'Aulas de turco', 'aulas-de-turco', true),
      (1065, 'Aulas de escrita criativa', 'aulas-de-escrita-criativa', true),
      (1066, 'Aulas de leitura dinâmica', 'aulas-de-leitura-dinamica', true),
      (1067, 'Aulas de técnicas de estudo', 'aulas-de-tecnicas-de-estudo', true),
      (1068, 'Aulas de mapas mentais', 'aulas-de-mapas-mentais', true),
      (1069, 'Aulas de teoria das cores', 'aulas-de-teoria-das-cores', true),
      (1070, 'Aulas de lettering', 'aulas-de-lettering', true),
      (1071, 'Aulas de storytelling', 'aulas-de-storytelling', true),
      (1072, 'Aulas de roteiro para vídeos', 'aulas-de-roteiro-para-videos', true),
      (1073, 'Aulas de vocabulário e pronúncia em inglês', 'aulas-de-vocabulario-e-pronuncia-em-ingles', true),
      (1074, 'Criação de e-books e diagramação', 'criacao-de-e-books-e-diagramacao', true),
      (1075, 'Criação de papelaria digital (cartões e certificados)', 'criacao-de-papelaria-digital-cartoes-e-certificados', true),
      (1076, 'Criação de wallpapers e artes digitais', 'criacao-de-wallpapers-e-artes-digitais', true),
      (1077, 'Criação de resumos e mapas de estudo', 'criacao-de-resumos-e-mapas-de-estudo', true),
      (1078, 'Aulas de coreano', 'aulas-de-coreano', true),
      (1079, 'Aulas de russo', 'aulas-de-russo', true),
      (1080, 'Aulas de árabe', 'aulas-de-arabe', true),
      (1081, 'Aulas de inglês para negócios', 'aulas-de-ingles-para-negocios', true),
      (1082, 'Aulas de inglês para conversação', 'aulas-de-ingles-para-conversacao', true),
      (1083, 'Aulas de espanhol para viagens', 'aulas-de-espanhol-para-viagens', true),
      (1084, 'Aulas de redação para o Enem', 'aulas-de-redacao-para-o-enem', true),
      (1085, 'Aulas de geometria', 'aulas-de-geometria', true),
      (1086, 'Aulas de estatística', 'aulas-de-estatistica', true),
      (1087, 'Aulas de lógica e raciocínio', 'aulas-de-logica-e-raciocinio', true),
      (1088, 'Aulas de gramática', 'aulas-de-gramatica', true),
      (1089, 'Aulas de literatura', 'aulas-de-literatura', true),
      (1090, 'Aulas de filosofia e sociologia', 'aulas-de-filosofia-e-sociologia', true),
      (1091, 'Aulas de guitarra', 'aulas-de-guitarra', true),
      (1092, 'Aulas de baixo', 'aulas-de-baixo', true),
      (1093, 'Aulas de violino', 'aulas-de-violino', true),
      (1094, 'Aulas de produção musical', 'aulas-de-producao-musical', true),
      (1095, 'Aulas de composição e letras', 'aulas-de-composicao-e-letras', true),
      (1096, 'Aulas de modelagem 3D', 'aulas-de-modelagem-3d', true),
      (1097, 'Aulas de web design', 'aulas-de-web-design', true),
      (1098, 'Aulas de HTML e CSS', 'aulas-de-html-e-css', true),
      (1099, 'Aulas de Python', 'aulas-de-python', true),
      (1100, 'Aulas de lógica de programação', 'aulas-de-logica-de-programacao', true),
      (1101, 'Aulas de PowerPoint e apresentações', 'aulas-de-powerpoint-e-apresentacoes', true),
      (1102, 'Aulas de aquarela', 'aulas-de-aquarela', true),
      (1103, 'Aulas de caligrafia', 'aulas-de-caligrafia', true),
      (1104, 'Aulas de origami', 'aulas-de-origami', true),
      (1105, 'Criação de ilustrações', 'criacao-de-ilustracoes', true),
      (1106, 'Criação de identidade visual', 'criacao-de-identidade-visual', true),
      (1107, 'Criação de convites digitais', 'criacao-de-convites-digitais', true),
      (1108, 'Criação de infográficos', 'criacao-de-infograficos', true),
      (1109, 'Roteiros e textos criativos', 'roteiros-e-textos-criativos', true),
      (1110, 'Redação de discursos e textos para eventos', 'redacao-de-discursos-e-textos-para-eventos', true),
      (1111, 'Edição de áudio e podcasts', 'edicao-de-audio-e-podcasts', true),
      (1112, 'Locução e narração de vídeos', 'locucao-e-narracao-de-videos', true),
      (1113, 'Limpeza de tapetes', 'limpeza-de-tapetes', false),
      (1114, 'Limpeza de colchão', 'limpeza-de-colchao', false),
      (1115, 'Limpeza de cortinas', 'limpeza-de-cortinas', false),
      (1116, 'Limpeza de garagem e quintal', 'limpeza-de-garagem-e-quintal', false),
      (1117, 'Lavagem de carpete automotivo', 'lavagem-de-carpete-automotivo', false),
      (1118, 'Lavagem de carros a domicílio', 'lavagem-de-carros-a-domicilio', false),
      (1119, 'Polimento e cristalização de pisos', 'polimento-e-cristalizacao-de-pisos', false),
      (1120, 'Passadeira', 'passadeira', false),
      (1121, 'Lavanderia e lavagem de roupas', 'lavanderia-e-lavagem-de-roupas', false),
      (1122, 'Costura e ajustes de roupas', 'costura-e-ajustes-de-roupas', false),
      (1123, 'Bordado e customização', 'bordado-e-customizacao', false),
      (1124, 'Organização de armários e closets', 'organizacao-de-armarios-e-closets', false),
      (1125, 'Troca de torneiras e misturadores', 'troca-de-torneiras-e-misturadores', false),
      (1126, 'Troca de sifões e flexíveis', 'troca-de-sifoes-e-flexiveis', false),
      (1127, 'Reparo de descarga e caixa acoplada', 'reparo-de-descarga-e-caixa-acoplada', false),
      (1128, 'Desentupimento de pias e ralos', 'desentupimento-de-pias-e-ralos', false),
      (1129, 'Instalação de vasos sanitários', 'instalacao-de-vasos-sanitarios', false),
      (1130, 'Reparo de vazamentos em torneiras', 'reparo-de-vazamentos-em-torneiras', false),
      (1131, 'Calafetagem e vedação de silicone', 'calafetagem-e-vedacao-de-silicone', false),
      (1132, 'Ajuste de portas e janelas', 'ajuste-de-portas-e-janelas', false),
      (1133, 'Instalação de portas e batentes', 'instalacao-de-portas-e-batentes', false),
      (1134, 'Instalação de portas de correr', 'instalacao-de-portas-de-correr', false),
      (1135, 'Instalação de prateleiras e nichos', 'instalacao-de-prateleiras-e-nichos', false),
      (1136, 'Instalação de suportes e ganchos', 'instalacao-de-suportes-e-ganchos', false),
      (1137, 'Reparo de cadeiras e estofados', 'reparo-de-cadeiras-e-estofados', false),
      (1138, 'Reforma de sofás', 'reforma-de-sofas', false),
      (1139, 'Reforma de colchões', 'reforma-de-colchoes', false),
      (1140, 'Lixamento e verniz de móveis', 'lixamento-e-verniz-de-moveis', false),
      (1141, 'Lixamento e raspagem de assoalho', 'lixamento-e-raspagem-de-assoalho', false),
      (1142, 'Aplicação de sinteco e verniz em piso', 'aplicacao-de-sinteco-e-verniz-em-piso', false),
      (1143, 'Instalação de piso laminado', 'instalacao-de-piso-laminado', false),
      (1144, 'Instalação de piso vinílico', 'instalacao-de-piso-vinilico', false),
      (1145, 'Instalação de rodapés', 'instalacao-de-rodapes', false),
      (1146, 'Reparo de rejunte', 'reparo-de-rejunte', false),
      (1147, 'Pintura de portões e grades', 'pintura-de-portoes-e-grades', false),
      (1148, 'Pintura de móveis', 'pintura-de-moveis', false),
      (1149, 'Pintura decorativa e texturas', 'pintura-decorativa-e-texturas', false),
      (1150, 'Aplicação de papel de parede', 'aplicacao-de-papel-de-parede', false),
      (1151, 'Aplicação de adesivos e vinil decorativo', 'aplicacao-de-adesivos-e-vinil-decorativo', false),
      (1152, 'Massa corrida e acabamento', 'massa-corrida-e-acabamento', false),
      (1153, 'Desmontagem de móveis', 'desmontagem-de-moveis', false),
      (1154, 'Montagem de bicicletas e ergométricos', 'montagem-de-bicicletas-e-ergometricos', false),
      (1155, 'Jardinagem de manutenção mensal', 'jardinagem-de-manutencao-mensal', false),
      (1156, 'Paisagismo residencial', 'paisagismo-residencial', false),
      (1157, 'Montagem de hortas em casa', 'montagem-de-hortas-em-casa', false),
      (1158, 'Plantio e transplante de mudas', 'plantio-e-transplante-de-mudas', false),
      (1159, 'Adubação e cuidado de gramados', 'adubacao-e-cuidado-de-gramados', false),
      (1160, 'Lavagem de calçadas e áreas externas', 'lavagem-de-calcadas-e-areas-externas', false),
      (1161, 'Cuidados com orquídeas e plantas ornamentais', 'cuidados-com-orquideas-e-plantas-ornamentais', false),
      (1162, 'Maquiagem social', 'maquiagem-social', false),
      (1163, 'Maquiagem para noivas', 'maquiagem-para-noivas', false),
      (1164, 'Penteados para festas', 'penteados-para-festas', false),
      (1165, 'Fotografia de produtos', 'fotografia-de-produtos', false),
      (1166, 'Reparo de bicicletas', 'reparo-de-bicicletas', false),
      (1167, 'Conserto de calçados', 'conserto-de-calcados', false),
      (1168, 'Fotógrafo de eventos', 'fotografo-de-eventos', false),
      (1169, 'Filmagem de eventos', 'filmagem-de-eventos', false),
      (1170, 'DJ para festas', 'dj-para-festas', false),
      (1171, 'Música ao vivo para eventos', 'musica-ao-vivo-para-eventos', false),
      (1172, 'Decoração de festas', 'decoracao-de-festas', false),
      (1173, 'Cerimonialista', 'cerimonialista', false),
      (1174, 'Convites e lembrancinhas personalizadas', 'convites-e-lembrancinhas-personalizadas', false),
      (1175, 'Embalagem para mudança', 'embalagem-para-mudanca', false),
      (1176, 'Organização de eventos pequenos', 'organizacao-de-eventos-pequenos', false),
      (1177, 'Serviço de lavagem de tênis', 'servico-de-lavagem-de-tenis', false),
      (1178, 'Lavagem de bolsas e acessórios', 'lavagem-de-bolsas-e-acessorios', false),
      (1179, 'Organização de despensa', 'organizacao-de-despensa', false),
      (1180, 'Montagem de quadro de avisos e murais', 'montagem-de-quadro-de-avisos-e-murais', false),
      (1181, 'Limpeza interna de geladeira', 'limpeza-interna-de-geladeira', false),
      (1182, 'Pendurar quadros e porta-retratos', 'pendurar-quadros-e-porta-retratos', false),
      (1183, 'Limpeza de forno e micro-ondas', 'limpeza-de-forno-e-micro-ondas', false),
      (1184, 'Limpeza de armários de cozinha', 'limpeza-de-armarios-de-cozinha', false),
      (1185, 'Limpeza de banheiro (faxina pesada)', 'limpeza-de-banheiro-faxina-pesada', false),
      (1186, 'Embrulho de presentes', 'embrulho-de-presentes', false),
      (1187, 'Pintura de portas internas', 'pintura-de-portas-internas', false),
      (1188, 'Pintura de rodapés e batentes', 'pintura-de-rodapes-e-batentes', false),
      (1189, 'Pintura de murais artísticos', 'pintura-de-murais-artisticos', false),
      (1190, 'Customização de camisetas', 'customizacao-de-camisetas', false),
      (1191, 'Reforma de bolsas e mochilas', 'reforma-de-bolsas-e-mochilas', false),
      (1192, 'Confecção de cortinas sob medida', 'confeccao-de-cortinas-sob-medida', false),
      (1193, 'Capas de almofada e costura decorativa', 'capas-de-almofada-e-costura-decorativa', false),
      (1194, 'Encadernação de trabalhos', 'encadernacao-de-trabalhos', false),
      (1195, 'Montagem de álbuns e porta-retratos', 'montagem-de-albuns-e-porta-retratos', false),
      (1196, 'Organização de sapatos e acessórios', 'organizacao-de-sapatos-e-acessorios', false),
      (1197, 'Organização de livros e estantes', 'organizacao-de-livros-e-estantes', false),
      (1198, 'Pintura de cercas de madeira baixas', 'pintura-de-cercas-de-madeira-baixas', false),
      (1199, 'Restauração de livros e cadernos', 'restauracao-de-livros-e-cadernos', false),
      (1200, 'Organização de armário de produtos de limpeza', 'organizacao-de-armario-de-produtos-de-limpeza', false),
      (1201, 'Limpeza de bicicletas', 'limpeza-de-bicicletas', false),
      (1202, 'Envernizamento de pequenos objetos de madeira', 'envernizamento-de-pequenos-objetos-de-madeira', false),
      (1203, 'Limpeza de gaveteiros e organizadores plásticos', 'limpeza-de-gaveteiros-e-organizadores-plasticos', false),
      (1204, 'Limpeza de prateleiras e estantes (poeira)', 'limpeza-de-prateleiras-e-estantes-poeira', false),
      (1205, 'Limpeza de mesas e cadeiras plásticas', 'limpeza-de-mesas-e-cadeiras-plasticas', false),
      (1206, 'Encerar e hidratar móveis de madeira', 'encerar-e-hidratar-moveis-de-madeira', false),
      (1207, 'Cuidado com couro e courino (hidratação)', 'cuidado-com-couro-e-courino-hidratacao', false),
      (1208, 'Lavagem de capas de almofada', 'lavagem-de-capas-de-almofada', false),
      (1209, 'Limpeza de lixeiras e áreas de lixo', 'limpeza-de-lixeiras-e-areas-de-lixo', false),
      (1210, 'Limpeza de pisos de varanda', 'limpeza-de-pisos-de-varanda', false),
      (1211, 'Limpeza de móveis de jardim', 'limpeza-de-moveis-de-jardim', false),
      (1212, 'Limpeza de móveis de vime e rattan', 'limpeza-de-moveis-de-vime-e-rattan', false),
      (1213, 'Limpeza de almofadas e pufes', 'limpeza-de-almofadas-e-pufes', false),
      (1214, 'Troca de puxadores e dobradiças', 'troca-de-puxadores-e-dobradicas', false),
      (1215, 'Revestimento de móveis com papel adesivo', 'revestimento-de-moveis-com-papel-adesivo', false),
      (1216, 'Troca de palhinha de cadeiras', 'troca-de-palhinha-de-cadeiras', false),
      (1217, 'Customização de tênis (pintura)', 'customizacao-de-tenis-pintura', false),
      (1218, 'Aplicação de verniz em portas', 'aplicacao-de-verniz-em-portas', false),
      (1219, 'Montagem de caixas e organizadores', 'montagem-de-caixas-e-organizadores', false),
      (1220, 'Limpeza de ferramentas e bancadas', 'limpeza-de-ferramentas-e-bancadas', false),
      (1221, 'Limpeza de portas e batentes', 'limpeza-de-portas-e-batentes', false),
      (1222, 'Limpeza de grades e portões', 'limpeza-de-grades-e-portoes', false),
      (1223, 'Organização de ferramentas e garagem', 'organizacao-de-ferramentas-e-garagem', false),
      (1224, 'Polimento de metais e talheres', 'polimento-de-metais-e-talheres', false),
      (1225, 'Aplicação de feltro em pés de cadeiras', 'aplicacao-de-feltro-em-pes-de-cadeiras', false)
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
