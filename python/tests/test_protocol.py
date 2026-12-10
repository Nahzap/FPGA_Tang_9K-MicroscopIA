from microscope_stage.protocol import (
    format_I_from_sense,
    format_T,
    parse_fdone,
    parse_tele,
)


def test_format_T():
    assert format_T(25200, 35616, 19, 15) == "T,25200,35616,19,15"


def test_format_I_from_sense_baseline():
    # sense_x=+1 sense_y=-1 → I,0,1
    assert format_I_from_sense(1, -1) == "I,0,1"
    assert format_I_from_sense(-1, -1) == "I,1,1"
    assert format_I_from_sense(1, 1) == "I,0,0"


def test_parse_tele_auto():
    line = "+019,+000,0025200,0035616,0025116,0035616,AUTO,0"
    t = parse_tele(line)
    assert t is not None
    assert t.pot_a == 19
    assert t.pot_b == 0
    assert t.tgt_x == 25200
    assert t.tgt_y == 35616
    assert t.s1 == 25116
    assert t.s2 == 35616
    assert t.state == "AUTO"
    assert t.settled is False


def test_parse_tele_brake_settled():
    line = "+000,+000,0000000,0000000,0000084,0000168,BRAKE,1"
    t = parse_tele(line)
    assert t is not None
    assert t.state == "BRAKE"
    assert t.settled is True
    assert t.s1 == 84
    assert t.s2 == 168


def test_parse_tele_rejects_noise():
    assert parse_tele("INFO:hello") is None
    assert parse_tele("GDONE,X,+015,00A0,00A0,01,00,001234") is None
    assert parse_tele("") is None


def test_parse_fdone():
    d = parse_fdone("GDONE,Y,+015,00A0,00A0,01,00,001234")
    assert d is not None
    assert d["kind"] == "G"
    assert d["axis"] == "Y"
