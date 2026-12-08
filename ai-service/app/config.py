"""Settings, read from the project's .env file (or real environment variables)."""
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict

PROJECT_ROOT = Path(__file__).resolve().parents[2]


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=PROJECT_ROOT / ".env", extra="ignore")

    oracle_host: str = "127.0.0.1"
    oracle_port: int = 1521
    oracle_service: str = "FREEPDB1"
    oracle_user: str = "DATAMIND_AI"
    oracle_password: str

    # comma-separated origins allowed to call the API from a browser (React dev server)
    cors_origins: str = "http://localhost:5173,http://127.0.0.1:5173"
    max_upload_mb: int = 20

    @property
    def dsn(self) -> str:
        return f"{self.oracle_host}:{self.oracle_port}/{self.oracle_service}"


settings = Settings()
