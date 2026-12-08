"""Generate synthetic customer data for DataMind AI.

All people are fake. Roughly 80% of rows are clean; the rest contain
deliberate problems so the validation and duplicate modules have work to do.
The same --seed always produces the same file, so tests are repeatable.

Outputs (for --prefix customers):
  customers.json         {"source": ..., "customers": [ {...}, ... ]}
  customers.csv          same rows as CSV
  customers_issues.csv   answer key: which row has which planted problem

Usage:
  python sample-data/generate_customers.py                      # 200 rows
  python sample-data/generate_customers.py --count 100000 --out-dir sample-data/large --prefix customers_100k
  python sample-data/generate_customers.py --count 100 --seed 7 --first-code 1001 --prefix customers_new
"""
import argparse
import csv
import json
import random
from datetime import date, timedelta
from pathlib import Path

FIRST_NAMES = [
    "Asha", "Rahul", "Priya", "Arjun", "Meera", "Vikram", "Anjali", "Karthik", "Divya", "Rohan",
    "Sneha", "Aditya", "Lakshmi", "Nikhil", "Fathima", "Joseph", "Ayesha", "Suresh", "Neha", "Manoj",
    "Emily", "James", "Sofia", "Liam", "Chen", "Yuki", "Omar", "Ana", "Lucas", "Grace",
    "José", "Zoë", "Seán", "Renée",
]
LAST_NAMES = [
    "Nair", "Menon", "Sharma", "Iyer", "Reddy", "Patel", "Kumar", "Pillai", "Das", "Varghese",
    "Thomas", "Khan", "Singh", "Gupta", "Rao", "Joshi", "Mathew", "Krishnan", "Bose", "Shetty",
    "Smith", "Brown", "Garcia", "Wang", "Tanaka", "Haddad", "Silva", "Müller", "O'Brien", "Fernández",
]
DOMAINS = ["gmail.com", "yahoo.com", "outlook.com", "example.com", "mail.in"]
CUSTOMER_TYPES = ["RETAIL", "CORPORATE", "SME", "GOVERNMENT"]
FIELDS = ["customer_code", "customer_name", "email", "phone", "customer_type", "date_of_birth"]

# Planted problems and how often they appear (relative weights).
# "clean" dominates so about 80% of rows are fine.
ISSUE_WEIGHTS = {
    "clean": 80,
    "missing_name": 2,
    "invalid_email": 3,
    "invalid_phone": 3,
    "unknown_type": 2,
    "invalid_date": 2,
    "future_birth_date": 1,
    "missing_code": 1,
    "exact_duplicate": 3,
    "near_duplicate": 4,
}


def random_phone(rng: random.Random) -> str:
    """A valid Indian mobile number in one of several real-world formats."""
    digits = str(rng.choice([6, 7, 8, 9])) + "".join(str(rng.randint(0, 9)) for _ in range(9))
    style = rng.randint(1, 4)
    if style == 1:
        return f"+91 {digits}"
    if style == 2:
        return f"+91-{digits[:5]}-{digits[5:]}"
    if style == 3:
        return f"{digits[:5]} {digits[5:]}"
    return digits


def clean_customer(rng: random.Random, row_no: int, first_code: int = 1) -> dict:
    first, last = rng.choice(FIRST_NAMES), rng.choice(LAST_NAMES)
    email_user = f"{first}.{last}".lower().replace("'", "") + str(rng.randint(1, 999))
    birth = date(1950, 1, 1) + timedelta(days=rng.randint(0, 365 * 55))
    return {
        "customer_code": f"CUST{first_code + row_no - 1:07d}",
        "customer_name": f"{first} {last}",
        "email": f"{email_user}@{rng.choice(DOMAINS)}",
        "phone": random_phone(rng),
        "customer_type": rng.choice(CUSTOMER_TYPES),
        "date_of_birth": birth.isoformat(),
    }


def swap_two_letters(text: str, rng: random.Random) -> str:
    """Simulate a typo: 'Menon' -> 'Mneon'."""
    if len(text) < 4:
        return text + "a"
    i = rng.randint(1, len(text) - 3)
    return text[:i] + text[i + 1] + text[i] + text[i + 2:]


def plant_issue(issue: str, rec: dict, history: list, rng: random.Random) -> tuple[dict, str]:
    """Damage a clean record according to `issue`. Returns (record, detail)."""
    if issue == "missing_name":
        rec["customer_name"] = rng.choice(["", "   ", None])
        return rec, "name empty or only spaces"
    if issue == "invalid_email":
        rec["email"] = rng.choice(["asha.nair@", "rahul.gmail.com", "priya@@mail.in", "no email", "x@y"])
        return rec, f"email '{rec['email']}'"
    if issue == "invalid_phone":
        rec["phone"] = rng.choice(["12345", "N/A", "98765abcde", "+91 00000", "999999999999999"])
        return rec, f"phone '{rec['phone']}'"
    if issue == "unknown_type":
        rec["customer_type"] = rng.choice(["VIP", "retail ", "Unknown", ""])
        return rec, f"customer_type '{rec['customer_type']}'"
    if issue == "invalid_date":
        rec["date_of_birth"] = rng.choice(["1990-02-31", "31/12/1985", "yesterday", "2001-13-01"])
        return rec, f"date_of_birth '{rec['date_of_birth']}'"
    if issue == "future_birth_date":
        # Fixed far-future range (not date.today()) so the same seed always gives the same file
        rec["date_of_birth"] = (date(2090, 1, 1) + timedelta(days=rng.randint(0, 3000))).isoformat()
        return rec, "date_of_birth in the future"
    if issue == "missing_code":
        rec["customer_code"] = None
        return rec, "customer_code missing"
    if issue == "exact_duplicate" and history:
        src_row, src = rng.choice(history)
        return dict(src), f"exact copy of row {src_row}"
    if issue == "near_duplicate" and history:
        src_row, src = rng.choice(history)
        dup = dict(rec)
        dup["email"], dup["phone"], dup["date_of_birth"] = src["email"], src["phone"], src["date_of_birth"]
        first, _, last = src["customer_name"].partition(" ")
        variant = rng.randint(1, 3)
        if variant == 1:
            dup["customer_name"] = f"  {first.upper()}   {last.lower()} "
            how = "different case and spacing"
        elif variant == 2:
            dup["customer_name"] = f"{first} {swap_two_letters(last, rng)}"
            how = "typo in last name"
        else:
            dup["customer_name"] = f"{first[0]}. {last}"
            how = "first name shortened to initial"
        return dup, f"near duplicate of row {src_row} ({how}), new customer_code"
    return rec, ""  # duplicate requested before any history exists -> stays clean


def generate(count: int, seed: int, first_code: int = 1) -> tuple[list, list]:
    rng = random.Random(seed)
    issues, weights = zip(*ISSUE_WEIGHTS.items())
    rows, answer_key, history = [], [], []
    for row_no in range(1, count + 1):
        rec = clean_customer(rng, row_no, first_code)
        issue = rng.choices(issues, weights)[0]
        detail = ""
        if issue != "clean":
            rec, detail = plant_issue(issue, rec, history, rng)
            if not detail:
                issue = "clean"
        if issue == "clean":
            history.append((row_no, dict(rec)))
        else:
            answer_key.append({"source_row_no": row_no, "issue": issue, "detail": detail})
        rows.append(rec)
    return rows, answer_key


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--count", type=int, default=200, help="number of customers (default 200)")
    parser.add_argument("--seed", type=int, default=42, help="random seed (default 42)")
    parser.add_argument("--out-dir", default="sample-data", help="output folder (default sample-data)")
    parser.add_argument("--prefix", default="customers", help="file name prefix (default customers)")
    parser.add_argument("--first-code", type=int, default=1,
                        help="number of the first customer code, e.g. 1001 -> CUST0001001 (default 1). "
                             "Use a new range to make a file of customers not loaded before.")
    args = parser.parse_args()

    rows, answer_key = generate(args.count, args.seed, args.first_code)
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)

    document = {"source": "SYNTHETIC_GENERATOR", "seed": args.seed, "record_count": len(rows), "customers": rows}
    with open(out / f"{args.prefix}.json", "w", encoding="utf-8") as f:
        json.dump(document, f, ensure_ascii=False, indent=2 if args.count <= 1000 else None)

    with open(out / f"{args.prefix}.csv", "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)

    with open(out / f"{args.prefix}_issues.csv", "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=["source_row_no", "issue", "detail"])
        writer.writeheader()
        writer.writerows(answer_key)

    counts: dict[str, int] = {}
    for item in answer_key:
        counts[item["issue"]] = counts.get(item["issue"], 0) + 1
    print(f"Wrote {len(rows)} customers to {out}/{args.prefix}.json and .csv")
    print(f"Clean rows: {len(rows) - len(answer_key)}  Rows with planted issues: {len(answer_key)}")
    for issue, n in sorted(counts.items(), key=lambda kv: -kv[1]):
        print(f"  {issue:<18} {n}")


if __name__ == "__main__":
    main()
