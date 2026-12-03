<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Contracts\ToolDescriptorRegistry;
use AgenTools\Reference\Adapters\RegistryToolPort;
use AgenTools\Tool\ToolDescriptor;

final class RegistryToolDescriptorRegistry implements ToolDescriptorRegistry
{
    public function __construct(private readonly RegistryToolPort $tools)
    {
    }

    public function descriptor(string $toolName): ?ToolDescriptor
    {
        foreach ($this->tools->discover() as $descriptor) {
            if ($descriptor->name === $toolName) {
                return $descriptor;
            }
        }

        return null;
    }
}
