# Spec: catálogo em 3 níveis (08/12/2026)

## Objetivo
Categoria (8) -> Serviço (51) -> Item (266). Fonte: `C:\Users\conta\OpenBot\Shared\Transfers\dba3cff8-4d01-4e6d-87bb-12fdde53d07b\Lista de serviços enxuta.xlsx`
(aba "Serviços": categoria, serviço, itens separados por vírgula, quantidade, presencial/remoto; aba "Mapeamento": cada uma das 200 categorias antigas -> serviço novo).

## Decisões do João
- Profissional marca a CATEGORIA inteira (não serviço nem item) e aceita ou não cada pedido.
- Cliente escolhe categoria, depois o serviço e a subcategoria (item).
- Os Termos (cláusula 3.7) serão ajustados depois. Não publicar o catálogo antes disso.

## Modelo (mudança mínima)
- Nova tabela `categoria_grupos` = as 8 categorias da tela.
- A tabela `categorias` continua sendo a unidade de pedido/perguntas/garantia: passa a ter os 51 serviços, cada um com `grupo_id`.
- Nova tabela `categoria_itens` = os 266 itens (por serviço).
- Pedido guarda `categoria_id` (serviço) + itens escolhidos (um ou mais; opcional para pedidos antigos).
- Marcar uma categoria vincula o profissional a todos os serviços dela (`profissional_categorias`), inclusive os criados depois (guardar a escolha do grupo). Limites hoje contados por categoria passam a contar por grupo.
- Nomes na tela: "Categoria" = grupo; "Serviço" = linha de `categorias`.
- Antigas: mapear pela aba "Mapeamento" (profissionais, pedidos abertos). Nada é apagado: antigas ficam inativas; pedidos encerrados não mudam. Reaproveitar a linha existente quando o serviço novo for o mesmo.
- Presencial/remoto vem da planilha.
- RLS/grants seguem o padrão do catálogo atual. Migration nova + rollback.

## API (contrato)
- `GET /v1/catalogo` -> `{"categorias":[{"id","nome","slug","ordem","servicos":[{"id","nome","slug","remoto","presencial","itens":[{"id","nome"}]}]}]}` (só ativos).
- Rotas atuais de categorias continuam funcionando (app antigo).
- Cadastro do profissional aceita `grupo_ids` (mantém `categoria_ids` por compatibilidade).
- Criar pedido aceita `item_ids` opcional; itens devem pertencer ao serviço (422 se não).
- Detalhe do pedido devolve os itens.
- Busca por texto também encontra por nome de item e de categoria.

## Critério de pronto
8 categorias, 51 serviços, 266 itens; as 200 antigas mapeadas; testes locais da parte alterada passando; rollback testado.

## Fora do escopo agora
Aplicar no banco real, publicar, alterar Termos.

## Ajuste (08/12, após resposta do João)
- Oficina, guincho e todos os automotivos FICAM ativos; os Termos serão ajustados para permitir.
- Cadastrar DESLIGADOS (inativos, fáceis de religar) até haver conferência de registro: serviço "Consultoria jurídica"; itens "imposto de renda", "MEI" (Consultoria financeira e contábil), "recarga de gás" (Ar-condicionado), "disjuntores" e "quadro de luz" (Eletricista), "cercas elétricas" (Câmeras), "estruturas metálicas" (Serralheiro).
- Totais no banco continuam 8/51/266; a API devolve só os ativos.
- Serviço novo numa categoria entra sozinho para quem a marcou, exceto os regulados.

## Decisão final do João (08/12): TODOS LIGADOS
- Substitui o "desligados" acima: todos os 51 serviços e 266 itens entram ativos, e entram sozinhos para quem marcou a categoria.
- Os regulados da lista acima ganham a marca `exige_registro` (serviço ou item); a API devolve o campo e o app mostra: "Este serviço pode exigir registro profissional. O Trato não confere esse registro."
- Aceito pelo João (08/12): cliente cancela sem perder nada se o profissional não tiver o registro (a equipe faz manualmente); oficina e guincho lançam só com chat e fotos.
