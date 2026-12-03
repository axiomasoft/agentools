<?php

declare(strict_types=1);

// Compiled by tools/package_gate.py: proves the TestKit namespace is reachable from a dev consumer.

use AgenTools\TestKit\InMemoryEventStore;

$store = new InMemoryEventStore();
