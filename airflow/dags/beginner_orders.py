from datetime import timedelta
import logging

import pendulum
from airflow.sdk import DAG, task


with DAG(
    dag_id="beginner_orders",
    schedule=None,
    start_date=pendulum.datetime(2026, 1, 1, tz="UTC"),
    catchup=False,
    is_paused_upon_creation=True,
    max_active_runs=1,
    default_args={
        "retries": 1,
        "retry_delay": timedelta(seconds=30),
        "execution_timeout": timedelta(minutes=2),
    },
    tags=["lab", "beginner"],
) as dag:

    @task
    def extract() -> list[dict]:
        return [
            {"id": 1, "amount": 100},
            {"id": 2, "amount": 200},
            {"id": 3, "amount": 50},
        ]

    @task
    def transform(orders: list[dict]) -> dict:
        if any(order["amount"] < 0 for order in orders):
            raise ValueError("Order amount must be non-negative")
        return {
            "order_count": len(orders),
            "total_amount": sum(order["amount"] for order in orders),
        }

    @task
    def report(summary: dict) -> None:
        logging.info("Order summary: %s", summary)

    report(transform(extract()))
