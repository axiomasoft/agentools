# Toolkit example

Copyable host for an external PHP package. It is not a product integration.
The host owns one tool, `label_pin`, and the confirmation ports. The SDK runs
the scenario, replays the same idempotency key, and accepts the confirmation.

From the repository root:

```
php examples/toolkit/run.php
```

The script loads `php/vendor/autoload.php`. If that file is missing:

```
composer install --working-dir=php --no-interaction --prefer-dist
```

`label_pin` is a write, so `GatePolicy` answers `ask` and the tool does not
run. `ConfirmationService::prepare` then `commit` accepts that call. Only the
accepted call is passed to `ScenarioRunner` through `IdempotencyCoordinator`.
A second run with `at1:toolkit-label-0001` returns the same result and does
not execute the tool again.

Idempotency and confirmation tokens use the in-memory dev doubles
`AgenTools\TestKit\InMemoryDeduplicationStore` and
`AgenTools\TestKit\InMemoryConfirmationTokenStore`. A copied package replaces
those two constructors with its own `IdempotencyStore` and
`ConfirmationTokenStore`. The call order stays the same.

Exit status is 0 when the gate holds the write, the accepted scenario
completes, and the replay stays at one execution. Any other result exits
non-zero.
