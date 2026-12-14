<?php

declare(strict_types=1);

namespace AgenTools\Decider;

enum AttemptKind: string
{
    case Model = 'model';
    case Tool = 'tool';
    case Publish = 'publish';
}
