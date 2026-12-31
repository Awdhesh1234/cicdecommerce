<?php

namespace App\Jobs;

use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Queue\Queueable;

class SendOrderEmail implements ShouldQueue
{
    use Queueable;

    public function handle(): void
    {
        logger('Order email processed successfully!');
    }
}