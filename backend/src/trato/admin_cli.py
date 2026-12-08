"""CLI administrativa do Trato para gestão segura da equipe e auditoria.

Permite:
- Incluir administradores fundadores (nunca reativa acesso revogado).
- Listar membros da equipe e respectivos papéis e alçadas.
- Ativar/desativar membros da equipe.
- Verificar a integridade criptográfica da cadeia de auditoria SHA-256.
"""

from __future__ import annotations

import argparse
import sys

from trato.persistencia.conexao import Banco


def aplicar_seed_fundadores(banco: Banco, membros: list[tuple[str, str]]) -> None:
    """Inclui como administrador só quem NUNCA esteve na equipe.

    Não cria conta de acesso nem define senha, e não altera linha que já existe: membro revogado
    ou inativo continua assim, sem alçada de volta. A alçada vem de `public.papeis_alcada`.
    Não executa o SQL de `supabase/seeds`.
    """
    incluidos: list[str] = []
    pulados: list[tuple[str, str]] = []
    with banco.transacao() as con:
        teto = con.execute(
            "select teto_centavos from public.papeis_alcada where papel = 'administrador'"
        ).fetchone()
        if teto is None:
            print("Erro: sem teto de administrador em public.papeis_alcada.", file=sys.stderr)
            sys.exit(1)
        for email, nome in membros:
            email = email.strip().lower()
            conta = con.execute(
                "select id from privado.conta_auth_por_email(%s)", (email,)
            ).fetchone()
            if conta is None:
                pulados.append((email, "conta não existe; crie pelo painel do Supabase"))
                continue
            uid = conta["id"]
            usuario = con.execute(
                "select status from public.usuarios where id = %s", (uid,)
            ).fetchone()
            if usuario is not None and usuario["status"] != "ativo":
                pulados.append((email, f"usuário com status '{usuario['status']}'"))
                continue
            con.execute(
                "insert into public.usuarios (id, nome) values (%s, %s) "
                "on conflict (id) do nothing",
                (uid, nome.strip()),
            )
            novo = con.execute(
                "insert into public.equipe (usuario_id, papel, alcada_centavos) "
                "values (%s, 'administrador', %s) on conflict (usuario_id) do nothing "
                "returning usuario_id",
                (uid, teto["teto_centavos"]),
            ).fetchone()
            if novo is not None:
                incluidos.append(email)
                continue
            atual = con.execute(
                "select ativo, revogado_em from public.equipe where usuario_id = %s", (uid,)
            ).fetchone()
            if atual["revogado_em"] is not None:
                motivo = "acesso revogado; NÃO reativado"
            elif not atual["ativo"]:
                motivo = "membro inativo; NÃO reativado"
            else:
                motivo = "já está na equipe; nada alterado"
            pulados.append((email, motivo))

    print(f"Incluídos como administrador: {len(incluidos)}")
    for email in incluidos:
        print(f"- {email}")
    print(f"Pulados: {len(pulados)}")
    for email, motivo in pulados:
        print(f"- {email}: {motivo}")


def listar_equipe(banco: Banco) -> None:
    with banco.transacao() as con:
        linhas = con.execute(
            "select e.usuario_id, u.nome, e.papel, e.ativo, e.alcada_centavos, e.criado_em "
            "from public.equipe e "
            "left join public.usuarios u on u.id = e.usuario_id "
            "order by e.criado_em"
        ).fetchall()
    if not linhas:
        print("Nenhum membro na equipe.")
        return
    print(f"{'Nome':<25} | {'Papel':<15} | {'Ativo':<6} | {'Alçada':<12} | ID")
    print("-" * 80)
    for row in linhas:
        nome = row["nome"] or "(sem nome)"
        alcada = f"R$ {row['alcada_centavos'] / 100:.2f}" if row["alcada_centavos"] else "Ilimitada"
        print(
            f"{nome:<25} | {row['papel']:<15} | {str(row['ativo']):<6} | "
            f"{alcada:<12} | {row['usuario_id']}"
        )


def verificar_auditoria(banco: Banco) -> None:
    with banco.transacao() as con:
        primeira_falha = con.execute(
            "select public.verificar_cadeia_auditoria() as primeira_falha"
        ).fetchone()["primeira_falha"]
    if primeira_falha is None:
        print("Trilha de auditoria 100% íntegra (cadeia SHA-256 intacta).")
    else:
        print(
            f"Alerta: quebra de integridade na cadeia de auditoria no registro {primeira_falha}!",
            file=sys.stderr,
        )
        sys.exit(1)


def banco_da_config() -> Banco:
    from trato.config import obter_config

    cfg = obter_config()
    dsn = cfg.database_url.get_secret_value() or cfg.supabase_db_url.get_secret_value()
    if not dsn:
        print("Erro: DATABASE_URL ou SUPABASE_DB_URL não configurada no .env", file=sys.stderr)
        sys.exit(1)
    papel = cfg.trato_banco_papel if cfg.trato_banco_papel != "service_role" else ""
    return Banco(dsn, papel=papel)


def main() -> None:
    parser = argparse.ArgumentParser(description="CLI de Gestão Administrativa do Trato")
    sub = parser.add_subparsers(dest="comando", required=True)

    seed = sub.add_parser(
        "seed-fundadores",
        help="Inclui administradores que ainda não estão na equipe (não reativa ninguém)",
    )
    seed.add_argument(
        "--membro",
        nargs=2,
        action="append",
        required=True,
        metavar=("EMAIL", "NOME"),
        help="Conta já criada no Supabase; repita a opção para cada pessoa",
    )
    sub.add_parser("listar", help="Lista todos os membros da equipe cadastrados")
    sub.add_parser(
        "verificar-auditoria", help="Confere a integridade criptográfica da cadeia de auditoria"
    )

    args = parser.parse_args()
    banco = banco_da_config()

    if args.comando == "seed-fundadores":
        aplicar_seed_fundadores(banco, [(email, nome) for email, nome in args.membro])
    elif args.comando == "listar":
        listar_equipe(banco)
    elif args.comando == "verificar-auditoria":
        verificar_auditoria(banco)


if __name__ == "__main__":
    main()
