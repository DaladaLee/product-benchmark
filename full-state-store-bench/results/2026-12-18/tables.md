## Steady load steps

| System | offered/s | applied/s | name p50 / p99 s | bet p50 / p99 s | held | Mongo ops per applied event | engine CPU p50 % | mongod CPU p50 % |
|---|---:|---:|---|---|---|---:|---:|---:|
| Tapstate 0.10.2 | 10 | 10 | 0.67 / 1.23 | 0.38 / 0.65 | yes | 91.1 | 66 | 46 |
| Tapstate 0.10.2 | 20 | 20 | 0.72 / 1.37 | 0.43 / 0.76 | yes | 54.2 | 92 | 72 |
| Tapstate 0.10.2 | 30 | 30 | 0.74 / 1.54 | 0.47 / 0.88 | yes | 39.6 | 98 | 82 |
| Tapstate 0.10.2 | 40 | 40 | 0.93 / 1.76 | 0.55 / 0.98 | yes | 32.6 | 106 | 87 |
| Tapstate 0.10.2 | 60 | 60 | 0.95 / 2.03 | 0.84 / 1.92 | yes | 24.7 | 113 | 87 |
| Tapstate 0.10.2 | 70 | 68 | 1.77 / 2.78 | 20.16 / 27.37 | no | 21.6 | 143 | 82 |
| Tapstate 0.10.2 | 80 | 78 | 1.48 / 24.75 | 21.00 / 30.64 | no | 18.3 | 125 | 90 |
| Tapstate 0.10.2 | 90 | 88 | 5.05 / 41.04 | 23.47 / 33.06 | no | 15.5 | 110 | 113 |
| Tapstate 0.10.2 | 100 | 100 | 4.12 / 40.12 | 19.84 / 28.95 | no | 14.2 | 95 | 83 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 100 | 100 | 0.58 / 0.91 | 0.39 / 0.53 | yes | 3.4 | 25 | 42 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 300 | 299 | 0.70 / 0.96 | 0.41 / 0.50 | yes | 2.5 | 28 | 104 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 1000 | 991 | 1.05 / 1.92 | 0.77 / 1.80 | yes | 1.8 | 43 | 103 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 2000 | 1956 | 17.26 / 24.66 | 12.95 / 17.07 | no | 1.1 | 53 | 112 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 3000 | 2876 | 51.64 / 67.79 | 43.61 / 61.65 | no | 0.6 | 80 | 131 |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 4000 | 3730 | 94.83 / 126.18 | 80.19 / 120.14 | no | 0.4 | 43 | 133 |
| RisingWave 3.1.2 | 100 | 100 | 0.61 / 1.16 | 0.75 / 1.35 | yes | 1.4 | 30 | 58 |
| RisingWave 3.1.2 | 300 | 299 | 0.76 / 1.14 | 0.84 / 1.46 | yes | 1.1 | 23 | 67 |
| RisingWave 3.1.2 | 1000 | 991 | 0.75 / 1.29 | 1.23 / 1.94 | yes | 1.0 | 44 | 38 |
| RisingWave 3.1.2 | 2000 | 1955 | 0.85 / 1.37 | 1.00 / 1.62 | yes | 1.0 | 99 | 69 |
| RisingWave 3.1.2 | 3000 | 2873 | 4.20 / 6.10 | 3.69 / 5.97 | no | 0.9 | 147 | 100 |
| RisingWave 3.1.2 | 4000 | 3517 | 15.82 / 23.42 | 32.29 / 41.61 | no | 0.6 | 152 | 93 |

## Initial load, burst, kill -9

| System | initial load (140k rows) s | correctness cases | burst events | burst drained at /s | kill: worst probe latency s | kill: back to normal after s | kill: new mismatches |
|---|---:|---|---:|---:|---:|---:|---|
| Tapstate 0.10.2 | 876 | 15/15 | 203182 | 121 | 78.40 | 76.00 | none |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | 359 | 15/15 | 169403 | 2231 | 32.90 | 46.40 | none |
| RisingWave 3.1.2 | 20 | 15/15 | 166102 | 3016 | 20.90 | 23.60 | none |

## Failed correctness cases


## Residual mismatches after each check

- Tapstate 0.10.2 check-after-10.json: exact
- Tapstate 0.10.2 check-after-100.json: exact
- Tapstate 0.10.2 check-after-20.json: exact
- Tapstate 0.10.2 check-after-30.json: exact
- Tapstate 0.10.2 check-after-40.json: exact
- Tapstate 0.10.2 check-after-60.json: exact
- Tapstate 0.10.2 check-after-burst.json: exact
- Tapstate 0.10.2 check-after-kill.json: exact
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-100.json: {'missing_doc': 4}
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-1000.json: {'missing_doc': 38}
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-2000.json: {'missing_doc': 10, 'contacts': 4, 'bets_count': 4, 'total_wagered': 4}
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-300.json: {'missing_doc': 33}
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-3000.json: {'missing_doc': 1}
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-4000.json: exact
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-burst.json: exact
- Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) check-after-kill.json: exact
- RisingWave 3.1.2 check-after-100.json: exact
- RisingWave 3.1.2 check-after-1000.json: exact
- RisingWave 3.1.2 check-after-2000.json: exact
- RisingWave 3.1.2 check-after-300.json: exact
- RisingWave 3.1.2 check-after-3000.json: exact
- RisingWave 3.1.2 check-after-4000.json: exact
- RisingWave 3.1.2 check-after-burst.json: exact
- RisingWave 3.1.2 check-after-kill.json: exact

## Idle footprint (after initial load)

| System | container | CPU % | memory MiB |
|---|---|---:|---:|
| Tapstate 0.10.2 | bench-browser-gateway-1 | 0.00% | 2.16MiB |
| Tapstate 0.10.2 | bench-server-1 | 27.05% | 1.45GiB |
| Tapstate 0.10.2 | bench-postgres-1 | 0.00% | 48.67MiB |
| Tapstate 0.10.2 | bench-mysql-1 | 0.28% | 411.7MiB |
| Tapstate 0.10.2 | bench-mongo-1 | 11.80% | 971.6MiB |
| Tapstate 0.10.2 | mongo | 3.61% | 432.7MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-connect-1 | 4.07% | 1.239GiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-taskmanager-1 | 223.42% | 1.003GiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-kafka-1 | 1.60% | 557.7MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-jobmanager-1 | 65.43% | 531.5MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-postgres-1 | 0.00% | 45.97MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-mysql-1 | 4.60% | 417MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | bench-mongo-1 | 0.46% | 362.7MiB |
| Debezium 3.8 + Kafka 4.4 + Flink 1.20.6 (forced materializer) | mongo | 3.46% | 404.8MiB |
| RisingWave 3.1.2 | bench-risingwave-1 | 10.38% | 681.5MiB |
| RisingWave 3.1.2 | bench-postgres-1 | 4.58% | 49.97MiB |
| RisingWave 3.1.2 | bench-mongo-1 | 0.37% | 108.4MiB |
| RisingWave 3.1.2 | bench-mysql-1 | 3.62% | 402.8MiB |
| RisingWave 3.1.2 | mongo | 2.80% | 405.8MiB |
