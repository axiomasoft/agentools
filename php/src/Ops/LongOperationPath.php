<?php

declare(strict_types=1);

namespace AgenTools\Ops;

/** How a long operation is driven: through a bound task or synchronously (LOP-2). */
enum LongOperationPath: string
{
    case TaskBacked = 'task';
    case Synchronous = 'sync';
}
