"""CSV upload support: turn a customers CSV into the JSON the database expects.

The database has one import path (JSON). A CSV is converted here first, with
Python's csv module, so quoted values, commas inside quotes and names like
O'Brien are handled correctly - never by splitting lines on commas.
"""
import csv
import io
import json

FIELDS = ["customer_code", "customer_name", "email", "phone", "customer_type", "date_of_birth"]


def csv_to_customers_json(data: bytes) -> str:
    """CSV bytes -> '{"source": "CSV_UPLOAD", "customers": [...]}'. Raises ValueError on bad files."""
    try:
        text = data.decode("utf-8-sig")  # -sig also removes an Excel byte-order mark
    except UnicodeDecodeError as exc:
        raise ValueError("CSV file must be UTF-8 encoded") from exc

    reader = csv.DictReader(io.StringIO(text, newline=""))
    if not reader.fieldnames:
        raise ValueError("CSV file is empty")

    headers = [(h or "").strip().lower() for h in reader.fieldnames]
    missing = [f for f in FIELDS if f not in headers]
    if missing:
        raise ValueError(f"CSV is missing column(s): {', '.join(missing)}")

    customers = []
    for raw in reader:
        row = {(k or "").strip().lower(): v for k, v in raw.items()}
        # empty cells become null; values are otherwise kept exactly as sent
        customers.append({f: (row.get(f) if row.get(f) not in ("", None) else None) for f in FIELDS})

    if not customers:
        raise ValueError("CSV file has a header but no customer rows")
    return json.dumps({"source": "CSV_UPLOAD", "customers": customers}, ensure_ascii=False)
