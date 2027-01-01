<?php

use Illuminate\Support\Facades\Route;
use App\Models\Product;

Route::get('/', function () {
    $products = Product::all();
    return view('welcome', compact('products'));
});

Route::post('/products', function () {
    return Product::create([
        'name' => 'Laptop',
        'price' => 55000,
    ]);
});
Route::get('/version', function () {
    return response()->json([
        'application' => 'mini-ecommerce',
        'version' => env('APP_VERSION', 'V1'),
    ]);
});
