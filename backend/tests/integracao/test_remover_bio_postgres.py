"""BE-219-PERFIL no Postgres local: o id da biografia é o mesmo em SQL e em Python."""

from __future__ import annotations

import pytest

from trato.profissional.repositorio import ID_DA_BIO_SQL, id_da_bio

from .test_corrida_texto_portfolio_postgres import cena  # noqa: F401 - fixture
from .test_disputa_painel_postgres import equipe  # noqa: F401 - fixture
from .test_pagamento_postgres import migrations_novas, pg  # noqa: F401

pytestmark = pytest.mark.integracao


@pytest.mark.parametrize(
    "bio",
    ["Pintor há 10 anos!", "AÇÃO — Straße, ØRSTED\n", "...", "✨ Reformas ✨", "a"],
)
def test_paridade_do_id_da_biografia(cenario, bio):
    with cenario.local.admin() as con:
        (achado,) = con.execute(
            f"select {ID_DA_BIO_SQL} from (select %s::text as bio) p",  # noqa: S608
            (bio,),
        ).fetchone()
    assert str(achado) == id_da_bio(bio)


def test_busca_no_postgres_ignora_a_biografia_removida(cena):  # noqa: F811
    http, dono = cena.pagto[0], cena.dono
    cab = cena.token("profissional")
    texto = "Afrescos qqzzmonumentais"
    r = http.patch("/v1/profissional/perfil", json={"bio": texto}, headers=cab)
    assert r.status_code == 200, r.text

    def achado() -> bool:
        r = http.get(
            "/v1/profissionais", params={"q": "qqzzmonumentais"}, headers=cena.token("cliente")
        )
        assert r.status_code == 200, r.text
        return dono in [i["id"] for i in r.json()["itens"]]

    assert achado()
    r = http.post(
        f"/v1/admin/medidas/perfil/{dono}/bio/{id_da_bio(texto)}/remover",
        json={"motivo": "O texto copia o trabalho de outra pessoa."},
        headers=cena.token("med_a"),
    )
    assert r.status_code == 201, r.text
    assert not achado()
