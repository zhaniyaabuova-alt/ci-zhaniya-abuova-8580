"""CI password-policy test for my variant (password_min_length = 16, password_require_symbol = yes).

1. Reads the variant values from infra/terraform.tfvars.
2. Checks that the Terraform secrets module generates passwords that follow them.
3. Generates passwords the same way as random_password does and checks them with the app checker.
4. Checks that weak passwords are rejected.
"""

import re
import secrets
import string
from pathlib import Path

from app.security import check_password

ROOT = Path(__file__).resolve().parent.parent
TFVARS = (ROOT / "infra" / "terraform.tfvars").read_text()
SECRETS_TF = (ROOT / "infra" / "modules" / "secrets" / "main.tf").read_text()
MAIN_TF = (ROOT / "infra" / "main.tf").read_text()

MIN_LENGTH = int(re.search(r"password_min_length\s*=\s*(\d+)", TFVARS).group(1))
REQUIRE_SYMBOL = re.search(r"password_require_symbol\s*=\s*(\w+)", TFVARS).group(1) == "true"
SPECIALS = re.search(r'override_special\s*=\s*"([^"]+)"', SECRETS_TF).group(1)


def test_variant_values():
    assert MIN_LENGTH == 16
    assert REQUIRE_SYMBOL is True


def test_terraform_generates_long_enough_passwords():
    # main.tf passes max(var.password_min_length, 24) to the secrets module
    assert "max(var.password_min_length" in MAIN_TF
    assert re.search(r"min_special\s*=\s*var\.require_symbol \? 2 : 0", SECRETS_TF)
    assert re.search(r"\n\s*special\s*=\s*var\.require_symbol", SECRETS_TF)


def generated_like_terraform(length: int = 24) -> str:
    """Same rules as random_password in modules/secrets: 2 upper, 2 lower, 2 digits, 2 specials."""
    chars = [secrets.choice(string.ascii_uppercase) for _ in range(2)]
    chars += [secrets.choice(string.ascii_lowercase) for _ in range(2)]
    chars += [secrets.choice(string.digits) for _ in range(2)]
    chars += [secrets.choice(SPECIALS) for _ in range(2)]
    pool = string.ascii_letters + string.digits + SPECIALS
    chars += [secrets.choice(pool) for _ in range(length - len(chars))]
    secrets.SystemRandom().shuffle(chars)
    return "".join(chars)


def test_generated_passwords_satisfy_policy():
    for _ in range(500):
        result = check_password(generated_like_terraform(max(MIN_LENGTH, 24)), MIN_LENGTH)
        assert result["ok"], result


def test_weak_passwords_rejected():
    assert not check_password("Ab1!", MIN_LENGTH)["ok"]  # too short
    assert not check_password("Abcdefghijklmn1234567", MIN_LENGTH)["ok"]  # no symbol
    assert not check_password("qwerty", MIN_LENGTH)["ok"]  # common
