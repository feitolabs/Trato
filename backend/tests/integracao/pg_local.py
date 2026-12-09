"""Postgres LOCAL e descartável (pgserver) com as migrations do Trato. Nunca toca no Supabase.

Os stubs do que o Supabase já traz (schema auth, roles, storage) vêm de
`supabase/testes/banco_local.py`: lemos só as constantes dele (sem importar o psycopg2 dele).
"""

from __future__ import annotations

import ast
from pathlib import Path
from typing import Any

import psycopg

RAIZ = Path(__file__).resolve().parents[3]
# Migrations que a persistência usa (F3.8 é de RLS/app).
MIGRATIONS = (
    "f32_identidade",
    "revogar_execute",
    "f33_pedidos",
    "f34_execucao",
    "f35_dinheiro",
    "f36_disputas",
    "f37_chat",
    "mensagens_entregue_em",
    "modalidade_remoto",
    "perfil_nota_e_concluidos",
    "profissional_disponibilidade_portfolio_uploads",
    "lgpd_exclusao_consentimentos",
    "admin_sugestoes_completas",
    "painel_admin_ds_v2",
    "alertas_risco_fluxo",
    "campanhas_tipo",
    "avaliacao_nota_decimal",
    "avaliacao_criterios",
    "reagendamentos",
    "indicacoes",
    "conta_enderecos_favoritos_contatos",
    "recorrencias",
    "janelas_indisponibilidade",
    # moedas_tipo_indicacao fica só no bloco abaixo: precisa de moedas_lancamentos.
)


def _reaproveitar_do_banco_local() -> dict[str, Any]:
    fonte = (RAIZ / "supabase" / "testes" / "banco_local.py").read_text(encoding="utf-8")
    nomes = {"STUBS", "PADROES", "sem_btree_gist"}
    pedaco = []
    for no in ast.parse(fonte).body:
        if isinstance(no, ast.Assign) and any(
            isinstance(a, ast.Name) and a.id in nomes for a in no.targets
        ):
            pedaco.append(no)
        elif isinstance(no, ast.FunctionDef) and no.name in nomes:
            pedaco.append(no)
    espaco: dict[str, Any] = {}
    exec(compile(ast.Module(pedaco, []), "banco_local", "exec"), espaco)  # noqa: S102
    return espaco


class BancoLocal:
    """Sobe o Postgres embutido, cria os stubs e aplica as migrations (como superusuário)."""

    pular: tuple[str, ...] = ()  # padrões que um teste de "antes da migration" deixa de fora

    def __init__(self, pasta: Path, nome: str = "pgdata") -> None:
        import pgserver  # importado aqui: sem ele os testes de integração são pulados

        ref = _reaproveitar_do_banco_local()
        self.servidor = pgserver.get_server(pasta / nome, cleanup_mode="delete")
        self.uri: str = self.servidor.get_uri()
        with self.admin() as con:
            con.execute(ref["STUBS"])
            # O auth.users do Supabase tem e-mail e último acesso; o stub só tem id. Como no
            # Supabase, o service_role NÃO lê auth.users: o backend passa por privado.contas_auth.
            con.execute("alter table auth.users add column if not exists email text")
            con.execute(
                "alter table auth.users add column if not exists last_sign_in_at timestamptz"
            )
            for coluna in ("email_confirmed_at", "phone_confirmed_at"):
                con.execute(f"alter table auth.users add column if not exists {coluna} timestamptz")
            con.execute(ref["PADROES"]["real"])
            for arquivo in sorted((RAIZ / "supabase" / "migrations").glob("*.sql")):
                if not any(chave in arquivo.name for chave in MIGRATIONS):
                    continue
                sql = arquivo.read_text(encoding="utf-8")
                if "f32_identidade" in arquivo.name:
                    sql = ref["sem_btree_gist"](sql)  # o pgserver não traz btree_gist
                con.execute(sql)
                if "revogar_execute" in arquivo.name:
                    con.execute(
                        "alter default privileges in schema public "
                        "revoke execute on functions from public"
                    )
            self._grants_do_service_role_da_f32(con)
            # Migrations de grants posteriores à F3.8b: precisam rodar depois do trecho acima,
            # que faz `revoke all` nessas tabelas (em produção a ordem cronológica já garante isso).
            # Mesmo grant da F3.8a (que não roda aqui) para o schema das funções internas.
            con.execute("grant usage on schema privado to service_role")
            for padrao in (
                "*admin_catalogo_delete.sql",
                "*grants_alcada_uploads.sql",
                "*contas_auth_para_backend.sql",
                "*financeiro_contestacoes_fechamento.sql",
                "*disputas_responsavel.sql",
                "*profissional_recebimento_disponivel_ausencia.sql",
                "*cupons_usos_desconto_pagamento.sql",
                "*remove_faixas_taxa.sql",
                "*moedas_gamificacao.sql",
                "*moedas_desconto.sql",
                "*ranking_config.sql",
                "*moedas_orcamento.sql",
                "*moedas_reservas.sql",
                "*exclusividade_schema.sql",
                "*exclusividade_funcoes.sql",
                "*cpf_opcional_cadastro.sql",
                "*avaliacao_nota_decimal.sql",
                "*avaliacao_criterios.sql",
                "*reagendamentos.sql",
                "*indicacoes.sql",
                "*recorrencias.sql",
                "*moedas_tipo_indicacao.sql",
                "*profissional_mei.sql",
                "*perfis_profissional_tipo_cnpj.sql",
                "*termos_v12_cancelamento_ausencia_exclusividade.sql",
                "*moedas_saldo_e_estorno_validade.sql",
                "*exclusividade_cliente.sql",
                # 22.3: recriam funções da exclusividade; vêm depois dela.
                "*exclusividade_prazo_falha.sql",
                "*orcamento_validade_falha.sql",
                "*sac_chamados.sql",
                "*medidas_conta.sql",
                "*disputa_contestacoes.sql",
                "*aceites_termos_imutaveis.sql",
                "*nota_material_contestacoes.sql",
                "*incidentes_seguranca.sql",
                "*avaliacoes_moderacao.sql",
                "*lgpd_pedidos_titular.sql",
                "*compensacao_repasses.sql",
                "*ausencia_foto_chegada.sql",
                "*compensacao_regresso_proposta.sql",
                "*anonimizacao_contestacao_medida.sql",
                "*config_lembretes.sql",
                "*retorno_e_impedimento_conta.sql",
                "*trava_saque_fraude.sql",
                "*contrato_vigente_por_pedido.sql",
                # Ordem de docs/ordem-publicacao-banco.md (22 a 28).
                "*contrato_versao_termos.sql",
                "*nota_peso_recente.sql",
                "*acessos_conta.sql",
                "*tratinhos_guarda_restauracao.sql",
                "*preservar_registros_incidente.sql",
                "*bloquear_conta_anonimizada.sql",
                "*restauracao_so_lotes_do_encerramento.sql",
                "*aditivo_pago_uma_vez.sql",
                "*expurgo_serializado.sql",
                "*trava_fraude_reversao.sql",
                "*fuso_e_desempate.sql",
                "*retencao_registros.sql",
                "*compensacao_reduzir.sql",
                "*selo_eventos.sql",
                "*disputa_resultado_esperado.sql",
                "*checkout_sem_codigo_casos.sql",
                "*checkout_sem_codigo_fase2.sql",
                "*disputa_pedidos_informacao.sql",
                "*pedidos_substituicao_77.sql",
                "*eventos_forca_maior.sql",
                "*presencas_checkin_exige_codigo.sql",
                "*fundadores_e_destaque.sql",
                "*catalogo_3_niveis.sql",
                "*confirmacao_auth.sql",
                "*catalogo_suspensao_servico_novo.sql",
                "*termos_versao_111.sql",
                "*vinculo_suspenso_removido.sql",
            ):
                if padrao in self.pular:
                    continue
                for arquivo in sorted((RAIZ / "supabase" / "migrations").glob(padrao)):
                    if "contrato_vigente" in arquivo.name:
                        # A migration redefine funções de acesso que usam `eh_equipe` (F3.8a,
                        # que não roda aqui): no banco local ninguém é da equipe por RLS.
                        con.execute(
                            "create or replace function privado.eh_equipe(variadic papeis "
                            "text[]) returns boolean language sql stable as 'select false'"
                        )
                    con.execute(arquivo.read_text(encoding="utf-8"))
            # Tabelas do painel (admin_sugestoes_*, painel_admin_*): no Supabase o service_role as
            # recebe por privilégio padrão; no banco local precisamos conceder.
            # papeis_alcada NÃO entra aqui: em produção ela ficou sem grant e o login do painel
            # quebrou; o grant dela vem da migration grants_alcada_uploads, como no Supabase.
            con.execute(
                "grant select, insert, update, delete on public.cupons, "
                "public.campanhas_notificacao, public.alertas_risco to service_role"
            )

    def _grants_do_service_role_da_f32(self, con: psycopg.Connection[Any]) -> None:
        """Os privilégios do `service_role` nas tabelas da F3.2 vêm da F3.8b, que depende das
        tabelas de dinheiro (F3.5/F3.6) e não roda aqui. Aplicamos só esse trecho dela."""
        sql = (RAIZ / "supabase" / "migrations").glob("*f38b_policies_rls.sql")
        texto = next(sql).read_text(encoding="utf-8")
        inicio = texto.index("revoke all on table public.usuarios,")
        fim = texto.index("revoke all on all sequences in schema public")
        con.execute(texto[inicio:fim])

    def admin(self) -> psycopg.Connection[Any]:
        """Conexão de superusuário, com commit automático (só para montar o cenário)."""
        return psycopg.connect(self.uri, autocommit=True)

    def fechar(self) -> None:
        self.servidor.cleanup()
