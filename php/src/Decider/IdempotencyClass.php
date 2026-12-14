<?php

declare(strict_types=1);

namespace AgenTools\Decider;

enum IdempotencyClass: string
{
    case ReadOnly = 'read_only';
    case Keyed = 'keyed';
    case NonIdempotent = 'non_idempotent';
}
