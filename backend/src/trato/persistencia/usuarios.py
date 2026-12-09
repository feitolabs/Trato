"""Usuários e perfis. O login é do Supabase Auth; a linha em `public.usuarios` nasce aqui, no
primeiro login válido, de forma idempotente (M11). O papel NUNCA vem do token."""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from typing import Any

from trato.api.auth import PapelUsuario
from trato.api.repositorios_app import PerfilDetalhe
from trato.persistencia.auditoria import registrar_na_transacao
from trato.persistencia.comum import como_uuid
from trato.persistencia.conexao import Banco
from trato.persistencia.erros import DadosInvalidos, Duplicado
from trato.profissional.nota import SQL_PUBLICADA

STATUS_QUE_ENTRAM = ("ativo", "restrito")
NOME_PADRAO = "Novo usuário"
NOME_MAX = 120


def nome_de_exibicao(bruto: object) -> str:
    """Nome para mostrar, vindo do token do provedor de login (só exibição, nunca autorização)."""
    if not isinstance(bruto, str):
        return NOME_PADRAO
    limpo = " ".join(bruto.split())[:NOME_MAX]
    return limpo or NOME_PADRAO


@dataclass(frozen=True)
class PerfilUsuario:
    id: str
    nome: str
    status: str
    papel: PapelUsuario
    criado_em: datetime | None = None


CPF_EM_USO = "Este CPF já está cadastrado em outra conta."
CELULAR_EM_USO = (
    "Este celular já está em uso em outra conta. Entre nessa conta ou informe outro número."
)


def _conta_abandonada(con: Any, usuario_id: str) -> bool:
    """Cadastro que ficou pela metade (ex.: e-mail digitado errado): nunca entrou, e-mail e
    celular não confirmados no auth, ativa, sem perfil profissional, equipe ou cadastro no
    pagamento. Na dúvida (inclusive sem as funções no banco), não é."""
    tem = con.execute(
        "select to_regprocedure('privado.contas_auth(uuid[])') is not null "
        "and to_regprocedure('privado.confirmacao_auth(uuid)') is not null as tem"
    ).fetchone()
    if not tem["tem"]:
        return False
    confirmou = con.execute(
        "select email_confirmado, telefone_confirmado from privado.confirmacao_auth(%s::uuid)",
        (usuario_id,),
    ).fetchone()
    if (
        confirmou is None
        or confirmou["email_confirmado"] is not False
        or confirmou["telefone_confirmado"] is not False
    ):
        return False
    conta = con.execute(
        "select ultimo_acesso from privado.contas_auth(%s::uuid[])", ([usuario_id],)
    ).fetchone()
    if conta is None or conta["ultimo_acesso"] is not None:
        return False
    livre = con.execute(
        "select 1 from public.usuarios u join public.usuarios_privados p on p.usuario_id = u.id "
        "where u.id = %s and u.status = 'ativo' "
        "and p.telefone_confirmado_em is null and p.email_confirmado_em is null "
        "and p.stripe_customer_id is null and p.stripe_account_id is null "
        "and not exists (select 1 from public.equipe e where e.usuario_id = u.id) "
        "and not exists (select 1 from public.perfis_profissional f where f.usuario_id = u.id)",
        (usuario_id,),
    ).fetchone()
    return livre is not None


def _tomar_de_conta_abandonada(
    con: Any, usuario_id: str, cpf: str | None, telefone: str | None
) -> None:
    """CPF e celular que a pessoa ainda não tem: se estão numa conta abandonada, saem dela
    (a conta fica); numa conta de verdade, `Duplicado` sem dizer de quem. Mesma transação da
    gravação: se algo falhar depois, nada é retirado."""
    proprio = con.execute(
        "select cpf, telefone from public.usuarios_privados where usuario_id = %s", (usuario_id,)
    ).fetchone()
    campos = (("cpf", cpf, CPF_EM_USO), ("telefone", telefone, CELULAR_EM_USO))
    for coluna, valor, recusa in campos:
        if not valor or (proprio and proprio[coluna]):
            continue
        dono = con.execute(
            f"select usuario_id from public.usuarios_privados "  # noqa: S608 - coluna fixa
            f"where {coluna} = %s and usuario_id <> %s for update",
            (valor, usuario_id),
        ).fetchone()
        if dono is None:
            continue
        antigo = str(dono["usuario_id"])
        if not _conta_abandonada(con, antigo):
            raise Duplicado(recusa)
        con.execute(
            f"update public.usuarios_privados set {coluna} = null "  # noqa: S608 - coluna fixa
            "where usuario_id = %s",
            (antigo,),
        )
        registrar_na_transacao(  # mesma transação; o valor retirado nunca vai para a trilha
            con,
            ator_id=None,
            ator_tipo="sistema",
            acao="cadastro.dado_retirado_de_conta_abandonada",
            entidade="usuarios",
            entidade_id=antigo,
            depois={"campo": coluna, "novo_usuario_id": usuario_id},
            motivo="Conta nunca confirmada nem usada; dado informado em novo cadastro.",
        )


class UsuariosPostgres:
    def __init__(self, banco: Banco) -> None:
        self._banco = banco

    def garantir(self, usuario_id: str, nome: object = None) -> PerfilUsuario | None:
        """Cria `public.usuarios` (cliente, ativo) se ainda não existe. Idempotente: repetir não
        muda nada e duas chamadas ao mesmo tempo dão no mesmo. Devolve `None` se o id não existe
        em `auth.users` (token de quem não é do projeto)."""
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        try:
            with self._banco.transacao() as con:
                con.execute(
                    "insert into public.usuarios (id, nome) values (%s, %s) "
                    "on conflict (id) do nothing",
                    (achado, nome_de_exibicao(nome)),
                )
        except DadosInvalidos:  # chave estrangeira: o id não está em auth.users
            return None
        return self.perfil(usuario_id)

    def cpf_disponivel(self, cpf: str) -> bool:
        """Verdadeiro se nenhuma conta em uso tem esse CPF (comparação com os 11 dígitos)."""
        with self._banco.transacao() as con:
            achado = con.execute(
                "select usuario_id from public.usuarios_privados where cpf = %s limit 1", (cpf,)
            ).fetchone()
            return achado is None or _conta_abandonada(con, str(achado["usuario_id"]))

    def cpf_do_usuario(self, usuario_id: str) -> str | None:
        """CPF (11 dígitos) da própria conta, só para documento emitido ao dono (extrato)."""
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select cpf from public.usuarios_privados where usuario_id = %s", (achado,)
            ).fetchone()
        return linha["cpf"] if linha and linha["cpf"] else None

    def tem_cpf(self, usuario_id: str) -> bool:
        """Verdadeiro se a conta já tem CPF gravado."""
        achado = como_uuid(usuario_id)
        if achado is None:
            return False
        with self._banco.transacao() as con:
            linha = con.execute(
                "select 1 from public.usuarios_privados "
                "where usuario_id = %s and cpf is not null limit 1",
                (achado,),
            ).fetchone()
        return linha is not None

    def registrar_dados_privados(
        self,
        usuario_id: str,
        cpf: str | None = None,
        telefone: str | None = None,
        data_nascimento: object | None = None,
    ) -> bool:
        """Cria `usuarios_privados` (CPF, telefone e nascimento) uma única vez. Verdadeiro se
        criou ou gravou o CPF pela primeira vez, falso se a pessoa já tinha CPF. CPF de outra
        pessoa: `Duplicado`."""
        achado = como_uuid(usuario_id)
        if achado is None:
            raise DadosInvalidos("Usuário inválido.")
        with self._banco.transacao() as con:
            _tomar_de_conta_abandonada(con, achado, cpf, telefone)
            criada = con.execute(
                "insert into public.usuarios_privados "
                "(usuario_id, cpf, telefone, data_nascimento) "
                "values (%s, %s, %s, %s) on conflict (usuario_id) do nothing "
                "returning usuario_id",
                (achado, cpf, telefone, data_nascimento),
            ).fetchone()
            gravou_cpf = criada is not None and cpf is not None
            if criada is None and cpf is not None:
                atualizado = con.execute(
                    "update public.usuarios_privados set cpf = %s "
                    "where usuario_id = %s and cpf is null returning usuario_id",
                    (cpf, achado),
                ).fetchone()
                gravou_cpf = atualizado is not None
            if criada is None and telefone:
                con.execute(
                    "update public.usuarios_privados set telefone = %s "
                    "where usuario_id = %s and telefone is null",
                    (telefone, achado),
                )
            if criada is None and data_nascimento is not None:
                con.execute(
                    "update public.usuarios_privados set data_nascimento = %s "
                    "where usuario_id = %s and data_nascimento is null",
                    (data_nascimento, achado),
                )
        return criada is not None or gravou_cpf

    def data_nascimento(self, usuario_id: str) -> date | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select data_nascimento from public.usuarios_privados where usuario_id = %s",
                (achado,),
            ).fetchone()
        return linha["data_nascimento"] if linha else None

    def pode_vincular_sem_sessao(
        self, usuario_id: str, email: str, agora: datetime, janela: timedelta
    ) -> bool:
        """E-mail confere, a conta nunca entrou e a linha em `usuarios` (se já existe) é nova."""
        achado = como_uuid(usuario_id)
        if achado is None:
            raise DadosInvalidos("Usuário inválido.")
        with self._banco.transacao() as con:
            confere = con.execute(
                "select privado.confirmar_email_do_usuario(%s, %s) as ok",
                (achado, email.strip()),
            ).fetchone()
            if not (confere and confere["ok"]):
                return False
            # Conferir antes de chamar: sem a função (migration antiga) vale só a idade.
            tem = con.execute(
                "select to_regprocedure('privado.contas_auth(uuid[])') is not null as tem"
            ).fetchone()
            if tem["tem"]:
                conta = con.execute(
                    "select ultimo_acesso from privado.contas_auth(%s::uuid[])", ([achado],)
                ).fetchone()
                if conta is not None and conta["ultimo_acesso"] is not None:
                    return False
            linha = con.execute(
                "select criado_em from public.usuarios where id = %s", (achado,)
            ).fetchone()
        return linha is None or agora - linha["criado_em"] <= janela

    def email_por_identificador(self, digitos: str) -> str | None:
        """Resolve o e-mail de login pelo CPF (11 dígitos) ou telefone (10 a 13 dígitos)."""
        with self._banco.transacao() as con:
            if len(digitos) == 11:
                linha = con.execute(
                    "select privado.email_por_cpf(%s) as email", (digitos,)
                ).fetchone()
                if linha and linha["email"]:
                    return str(linha["email"])
            tel = digitos[2:] if digitos.startswith("55") and len(digitos) in (12, 13) else digitos
            linha_tel = con.execute(
                "select privado.email_por_telefone(%s) as email", (tel,)
            ).fetchone()
            if linha_tel and linha_tel["email"]:
                return str(linha_tel["email"])
        return None

    def vincular_cadastro(
        self,
        usuario_id: str,
        email: str,
        nome: str,
        cpf: str | None = None,
        telefone: str | None = None,
        data_nascimento: object | None = None,
    ) -> bool:
        """Confere em `auth.users` se `(usuario_id, email)` confere e grava `usuarios_privados`."""
        achado = como_uuid(usuario_id)
        if achado is None:
            raise DadosInvalidos("Usuário inválido.")
        with self._banco.transacao() as con:
            confere = con.execute(
                "select privado.confirmar_email_do_usuario(%s, %s) as ok",
                (achado, email.strip()),
            ).fetchone()
            if not (confere and confere["ok"]):
                return False
        self.garantir(usuario_id, nome)
        return self.registrar_dados_privados(usuario_id, cpf, telefone, data_nascimento)

    def perfil(self, usuario_id: str) -> PerfilUsuario | None:
        """Quem é e o que pode ser: equipe ativa > profissional aprovado > cliente.

        Só lê `usuarios`, `equipe` e `perfis_profissional`; dados pessoais
        (`usuarios_privados`) nunca passam por aqui.
        """
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select u.id, u.nome, u.status, u.criado_em, "
                "exists (select 1 from public.equipe e where e.usuario_id = u.id "
                "        and e.ativo and e.revogado_em is null) as eh_equipe, "
                "exists (select 1 from public.perfis_profissional p where p.usuario_id = u.id "
                "        and p.status = 'aprovado') as eh_profissional "
                "from public.usuarios u where u.id = %s",
                (achado,),
            ).fetchone()
        if linha is None:
            return None
        if linha["eh_equipe"]:
            papel = PapelUsuario.EQUIPE
        elif linha["eh_profissional"]:
            papel = PapelUsuario.PROFISSIONAL
        else:
            papel = PapelUsuario.CLIENTE
        return PerfilUsuario(
            str(linha["id"]), linha["nome"], linha["status"], papel, linha.get("criado_em")
        )

    def atualizar_nome(self, usuario_id: str, nome: str) -> None:
        achado = como_uuid(usuario_id)
        if achado is None:
            raise DadosInvalidos("Usuário inválido.")
        with self._banco.transacao() as con:
            con.execute(
                "update public.usuarios set nome = %s where id = %s",
                (nome_de_exibicao(nome), achado),
            )

    def tem_perfil_profissional(self, usuario_id: str) -> bool:
        achado = como_uuid(usuario_id)
        if achado is None:
            return False
        with self._banco.transacao() as con:
            return (
                con.execute(
                    "select 1 from public.perfis_profissional where usuario_id = %s", (achado,)
                ).fetchone()
                is not None
            )

    def status_perfil_profissional(self, usuario_id: str) -> str | None:
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select status from public.perfis_profissional where usuario_id = %s", (achado,)
            ).fetchone()
        return linha["status"] if linha else None

    def selos_conferidos_em(self, ids: Sequence[str]) -> dict[str, datetime]:
        """Termos 10.2: data da última verificação aprovada de cada profissional."""
        pares = {str(a): i for i in ids if (a := como_uuid(i)) is not None}
        if not pares:
            return {}
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select profissional_id, max(decidida_em) as em from public.verificacoes "
                "where status = 'aprovada' and decidida_em is not null "
                "and profissional_id = any(%s::uuid[]) group by profissional_id",
                (list(pares),),
            ).fetchall()
        return {pares[str(x["profissional_id"])]: x["em"] for x in linhas}

    def status_verificacao(self, usuario_id: str) -> str | None:
        """Status da verificação mais recente (enviada, em_analise, aprovada, recusada)."""
        achado = como_uuid(usuario_id)
        if achado is None:
            return None
        with self._banco.transacao() as con:
            linha = con.execute(
                "select status from public.verificacoes where profissional_id = %s "
                "order by enviada_em desc limit 1",
                (achado,),
            ).fetchone()
        return linha["status"] if linha else None

    def ids_para_aviso(self, depois_de: str | None, limite: int) -> list[str]:
        """Contas não anonimizadas, em ordem de id, para os avisos prévios."""
        marca = como_uuid(depois_de) if depois_de else None
        with self._banco.transacao() as con:
            linhas = con.execute(
                "select id from public.usuarios where status <> 'anonimizado' "
                "and (%s::uuid is null or id > %s::uuid) order by id limit %s",
                (marca, marca, limite),
            ).fetchall()
        return [str(x["id"]) for x in linhas]

    def detalhe(self, usuario_id: str) -> PerfilDetalhe | None:
        """O que o app mostra no Perfil. Sem documento, telefone ou e-mail (ficam fora daqui)."""
        base = self.perfil(usuario_id)
        if base is None:
            return None
        nivel = nota = servicos = taxa = None
        avaliacoes = 0
        if base.papel is PapelUsuario.PROFISSIONAL:
            with self._banco.transacao() as con:
                linha = con.execute(
                    "select nivel_verificacao, nota_publica, servicos_concluidos "
                    "from public.perfis_profissional where usuario_id = %s",
                    (base.id,),
                ).fetchone()
            if linha is not None:
                nivel = linha["nivel_verificacao"]
                nota = float(linha["nota_publica"]) if linha["nota_publica"] is not None else None
                servicos = int(linha["servicos_concluidos"])
                taxa = self._taxa_conclusao(base.id)
                avaliacoes = self._total_avaliacoes(base.id)
        return PerfilDetalhe(
            base.id,
            base.nome,
            base.papel,
            base.status,
            nivel,
            nota,
            servicos,
            taxa,
            avaliacoes,
            criado_em=base.criado_em,
        )

    def _total_avaliacoes(self, profissional_id: str) -> int:
        """Avaliações de clientes que entram na nota pública (mesmo filtro de `nota_publica`)."""
        with self._banco.transacao() as con:
            linha = con.execute(
                "select count(*) as n from public.avaliacoes a "  # noqa: S608
                "where a.avaliado_id = %s and a.direcao = 'cliente_para_profissional' "
                f"and {SQL_PUBLICADA}",
                (profissional_id,),
            ).fetchone()
        return int(linha["n"])

    def _taxa_conclusao(self, profissional_id: str) -> int | None:
        """Concluídos / (concluídos + cancelados) dos contratos do profissional, em %."""
        with self._banco.transacao() as con:
            linha = con.execute(
                "select count(*) filter (where p.status = 'concluido') as feitos, "
                "count(*) filter (where p.status = 'cancelado') as cancelados "
                "from public.contratos c join public.pedidos p on p.id = c.pedido_id "
                "where c.profissional_id = %s and c.status <> 'cancelado'",
                (profissional_id,),
            ).fetchone()
        encerrados = int(linha["feitos"]) + int(linha["cancelados"])
        if encerrados == 0:
            return None
        return round(100 * int(linha["feitos"]) / encerrados)
