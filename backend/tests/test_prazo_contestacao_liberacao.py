"""Termos 8.7 e 5.8: o prazo de contestar a decisão é em dias úteis (fuso de Brasília), então a
data em que o saldo pode sair depende do dia da semana. Datas fixas: não depende do relógio."""

from __future__ import annotations

from datetime import date, datetime, time, timedelta
from types import SimpleNamespace

import pytest

from trato.api.contestacao_disputa import _fim_do_prazo
from trato.financeiro.periodo import BRASILIA

SEM_FERIADO = SimpleNamespace(
    config=SimpleNamespace(
        carregar=lambda: SimpleNamespace(disputas=SimpleNamespace(feriados=frozenset()))
    )
)


@pytest.mark.parametrize(
    ("decidida", "ultimo_dia"),
    [
        (date(2026, 11, 23), date(2026, 11, 30)),  # segunda: 7 dias corridos
        (date(2026, 11, 24), date(2026, 12, 1)),
        (date(2026, 11, 25), date(2026, 12, 2)),
        (date(2026, 11, 26), date(2026, 12, 3)),
        (date(2026, 11, 27), date(2026, 12, 4)),  # sexta
        (date(2026, 11, 28), date(2026, 12, 4)),  # sábado: 6 dias corridos
        (date(2026, 11, 29), date(2026, 12, 4)),  # domingo: só 5 dias corridos
    ],
)
def test_cinco_dias_uteis_a_partir_de_cada_dia_da_semana(decidida, ultimo_dia):
    # 23h30 em Brasília já é o dia seguinte em UTC: vale o dia de Brasília
    for hora in (time(0, 0), time(23, 30)):
        inicio = datetime.combine(decidida, hora, BRASILIA)
        fim = _fim_do_prazo(SEM_FERIADO, inicio, 5)
        assert fim == datetime.combine(ultimo_dia, time.max, BRASILIA)
        assert fim - inicio >= timedelta(days=5)  # nunca menor que o prazo de liberação
