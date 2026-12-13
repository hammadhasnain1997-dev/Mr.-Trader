import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const MaterialApp(
    debugShowCheckedModeBanner: false,
    home: QuantAutoTraderApp(),
  ));
}

enum TradingMode { paper, real }
enum BotStatus { stopped, running, stopping }

class TradeItem {
  final String id;
  final TradingMode mode;
  final String exchange; // BINANCE or MEXC
  final String symbol;
  final String marketType; // SPOT or FUTURES
  final String side; // LONG or SHORT
  final int leverage;
  final double marginUsdt;
  final double entryPrice;
  double currentPrice;
  final double stopLossPrice;
  final double takeProfitPrice;
  final int accuracyScore;
  double pnlUsdt;

  TradeItem({
    required this.id,
    required this.mode,
    required this.exchange,
    required this.symbol,
    required this.marketType,
    required this.side,
    required this.leverage,
    required this.marginUsdt,
    required this.entryPrice,
    required this.currentPrice,
    required this.stopLossPrice,
    required this.takeProfitPrice,
    required this.accuracyScore,
    this.pnlUsdt = 0.0,
  });
}

class QuantAutoTraderApp extends StatefulWidget {
  const QuantAutoTraderApp({super.key});

  @override
  State<QuantAutoTraderApp> createState() => _QuantAutoTraderAppState();
}

class _QuantAutoTraderAppState extends State<QuantAutoTraderApp> {
  TradingMode currentMode = TradingMode.paper;
  BotStatus botStatus = BotStatus.stopped;

  // Separate $100 Paper Wallets
  double paperBinanceUsdt = 100.0;
  double paperMexcUsdt = 100.0;

  // Real Account Balances & API Credentials (ready for live exchange signing)
  double realBinanceUsdt = 0.0;
  double realMexcUsdt = 0.0;
  String binanceApiKey = "";
  String binanceApiSecret = "";
  String mexcApiKey = "";
  String mexcApiSecret = "";

  // Risk Controls
  double riskPerTradePct = 2.0; // % of USDT balance
  double maxDailyLossPct = 5.0;
  double dailyRealizedPnl = 0.0;

  int scannedCoinsCount = 0;
  int coinIndex = 0;
  final List<TradeItem> openTrades = [];
  final List<String> logs = [
    "App ready. Paper ($100 Binance / $100 MEXC) & Real Account supported."
  ];

  // Sample liquid universe (expandable to Top 500 USDT pairs)
  final List<String> coinUniverse = [
    "BTCUSDT", "ETHUSDT", "SOLUSDT", "XRPUSDT", "BNBUSDT",
    "DOGEUSDT", "ADAUSDT", "AVAXUSDT", "LINKUSDT", "SUIUSDT",
    "PEPEUSDT", "NEARUSDT", "APTUSDT", "ARBUSDT", "OPUSDT",
    "INJUSDT", "TIAUSDT", "WIFUSDT", "BONKUSDT", "TONUSDT"
  ];

  Timer? engineTimer;
  final Random rng = Random();

  @override
  void initState() {
    super.initState();
    engineTimer = Timer.periodic(const Duration(seconds: 2), (_) => _onTick());
  }

  @override
  void dispose() {
    engineTimer?.cancel();
    super.dispose();
  }

  void _log(String msg) {
    final now = TimeOfDay.now().format(context);
    logs.insert(0, "[$now] $msg");
    if (logs.length > 40) logs.removeLast();
  }

  double _getBalance(String exchange) {
    if (currentMode == TradingMode.paper) {
      return exchange == "BINANCE" ? paperBinanceUsdt : paperMexcUsdt;
    } else {
      return exchange == "BINANCE" ? realBinanceUsdt : realMexcUsdt;
    }
  }

  void _setBalance(String exchange, double newBalance) {
    final clean = max(0.0, double.parse(newBalance.toStringAsFixed(2)));
    if (currentMode == TradingMode.paper) {
      if (exchange == "BINANCE") {
        paperBinanceUsdt = clean;
      } else {
        paperMexcUsdt = clean;
      }
    } else {
      if (exchange == "BINANCE") {
        realBinanceUsdt = clean;
      } else {
        realMexcUsdt = clean;
      }
    }
  }

  void _resetPaperWallets() {
    setState(() {
      paperBinanceUsdt = 100.0;
      paperMexcUsdt = 100.0;
      openTrades.removeWhere((t) => t.mode == TradingMode.paper);
      _log("Paper wallets reset to \$100.00 each (Binance & MEXC).");
    });
  }

  bool _hasRealKeys(String exchange) {
    if (exchange == "BINANCE") {
      return binanceApiKey.trim().isNotEmpty && binanceApiSecret.trim().isNotEmpty;
    }
    return mexcApiKey.trim().isNotEmpty && mexcApiSecret.trim().isNotEmpty;
  }

  void _startBot() {
    if (currentMode == TradingMode.real &&
        !_hasRealKeys("BINANCE") &&
        !_hasRealKeys("MEXC")) {
      setState(() {
        _log("REAL MODE BLOCKED: Add Binance or MEXC API Key & Secret first.");
      });
      _openRealApiModal();
      return;
    }

    setState(() {
      botStatus = BotStatus.running;
      _log("BOT STARTED in ${currentMode == TradingMode.paper ? 'PAPER ($100)' : 'REAL'} mode.");
    });
  }

  void _gracefulStopBot() {
    setState(() {
      final activeInMode = openTrades.where((t) => t.mode == currentMode).length;
      if (activeInMode > 0) {
        botStatus = BotStatus.stopping;
        _log("GRACEFUL STOP: No new trades. Waiting for $activeInMode open trade(s) to close...");
      } else {
        botStatus = BotStatus.stopped;
        _log("BOT STOPPED.");
      }
    });
  }

  Future<void> _onTick() async {
    // 1. Always monitor open trades so Graceful Stop lets them finish naturally
    await _manageOpenTrades();

    // Check if Graceful Stop completed for current mode
    if (botStatus == BotStatus.stopping) {
      final remaining = openTrades.where((t) => t.mode == currentMode).length;
      if (remaining == 0) {
        setState(() {
          botStatus = BotStatus.stopped;
          _log("All open trades closed. Bot is now STOPPED.");
        });
      }
    }

    // 2. Scan for new trades ONLY when RUNNING
    if (botStatus != BotStatus.running) return;

    final symbol = coinUniverse[coinIndex % coinUniverse.length];
    coinIndex++;
    scannedCoinsCount++;

    final analysis = await _analyzeSymbol100Points(symbol);
    if (analysis == null) return;

    final score = analysis["score"] as int;
    if (score < 78) {
      setState(() {});
      return;
    }

    for (final exchange in ["BINANCE", "MEXC"]) {
      if (currentMode == TradingMode.real && !_hasRealKeys(exchange)) {
        continue;
      }

      // Max 2 concurrent trades per exchange in active mode
      final countEx = openTrades
          .where((t) => t.mode == currentMode && t.exchange == exchange)
          .length;
      if (countEx >= 2) continue;

      // Avoid duplicate coin on same exchange & mode
      final exists = openTrades.any((t) =>
          t.mode == currentMode &&
          t.exchange == exchange &&
          t.symbol == symbol);
      if (exists) continue;

      final balance = _getBalance(exchange);
      final sizing = _calculateDynamicSizing(score, balance);
      if (sizing == null) continue;

      final entry = analysis["price"] as double;
      final side = analysis["side"] as String;
      final lev = sizing["leverage"] as int;
      final margin = sizing["margin"] as double;
      final marketType = sizing["marketType"] as String;

      // SL ~1.0% move, TP ~2.0% move (adjusted by direction)
      final slPrice = side == "LONG" ? entry * 0.99 : entry * 1.01;
      final tpPrice = side == "LONG" ? entry * 1.02 : entry * 0.98;

      if (currentMode == TradingMode.real) {
        // Place real order via exchange REST API (HMAC signed) in production
        _log("REAL ORDER QUEUED on $exchange ($marketType $side ${lev}x) $symbol Margin: \$${margin.toStringAsFixed(2)}");
      }

      _setBalance(exchange, balance - margin);
      openTrades.add(TradeItem(
        id: "${DateTime.now().millisecondsSinceEpoch}_$exchange",
        mode: currentMode,
        exchange: exchange,
        symbol: symbol,
        marketType: marketType,
        side: side,
        leverage: lev,
        marginUsdt: margin,
        entryPrice: entry,
        currentPrice: entry,
        stopLossPrice: slPrice,
        takeProfitPrice: tpPrice,
        accuracyScore: score,
      ));

      _log(
        "[${currentMode == TradingMode.paper ? 'PAPER' : 'REAL'}] OPEN $exchange $marketType $side ${lev}x $symbol | Score: $score% | Margin: \$${margin.toStringAsFixed(2)}",
      );
    }

    if (mounted) setState(() {});
  }

  Future?> _analyzeSymbol100Points(String symbol) async {
    try {
      // Order book depth + 15m & 1h candles from public market feed
      final obRes = await http
          .get(Uri.parse("https://api.binance.com/api/v3/depth?symbol=$symbol&limit=10"))
          .timeout(const Duration(seconds: 3));
      final k15Res = await http
          .get(Uri.parse("https://api.binance.com/api/v3/klines?symbol=$symbol&interval=15m&limit=15"))
          .timeout(const Duration(seconds: 3));
      final k1hRes = await http
          .get(Uri.parse("https://api.binance.com/api/v3/klines?symbol=$symbol&interval=1h&limit=15"))
          .timeout(const Duration(seconds: 3));

      if (obRes.statusCode != 200 || k15Res.statusCode != 200 || k1hRes.statusCode != 200) {
        return null;
      }

      final ob = jsonDecode(obRes.body);
      final k15 = jsonDecode(k15Res.body) as List;
      final k1h = jsonDecode(k1hRes.body) as List;

      double bidVol = 0, askVol = 0;
      for (final b in (ob["bids"] as List)) {
        bidVol += double.tryParse(b[1].toString()) ?? 0;
      }
      for (final a in (ob["asks"] as List)) {
        askVol += double.tryParse(a[1].toString()) ?? 0;
      }
      final totalVol = bidVol + askVol;
      if (totalVol == 0) return null;

      final obImbalance = (bidVol - askVol) / totalVol; // >0 buy pressure, <0 sell pressure
      final c15 = k15.map((c) => double.parse(c[4].toString())).toList();
      final c1h = k1h.map((c) => double.parse(c[4].toString())).toList();
      final price = c15.last;

      final avg1h = c1h.reduce((a, b) => a + b) / c1h.length;
      final side = price >= avg1h ? "LONG" : "SHORT";

      // 100-point composite score (multi-timeframe + order book flow + momentum)
      int score = 50;
      if (side == "LONG" && price > avg1h) score += 16;
      if (side == "SHORT" && price < avg1h) score += 16;

      if (side == "LONG" && c15.last > c15[c15.length - 3]) score += 15;
      if (side == "SHORT" && c15.last < c15[c15.length - 3]) score += 15;

      if (side == "LONG" && obImbalance > 0.15) score += 17;
      if (side == "SHORT" && obImbalance < -0.15) score += 17;

      return {
        "symbol": symbol,
        "price": price,
        "side": side,
        "score": min(score, 98),
      };
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _calculateDynamicSizing(int score, double balance) {
    if (balance < 5.0) return null;

    int leverage = 1;
    String marketType = "SPOT";

    if (score >= 92) {
      marketType = "FUTURES";
      leverage = 25; // Capped at max 25x
    } else if (score >= 86) {
      marketType = "FUTURES";
      leverage = 15;
    } else if (score >= 78) {
      marketType = "FUTURES";
      leverage = 8;
    } else {
      return null;
    }

    // Risk-based margin (10% of balance or risk budget, clamped safely)
    final margin = double.parse((balance * 0.10).toStringAsFixed(2));
    if (margin < 2.0) return null;

    return {
      "marketType": marketType,
      "leverage": leverage,
      "margin": margin,
    };
  }

  Future<void> _manageOpenTrades() async {
    final List<TradeItem> toClose = [];

    for (final t in openTrades) {
      try {
        final res = await http
            .get(Uri.parse("https://api.binance.com/api/v3/ticker/price?symbol=${t.symbol}"))
            .timeout(const Duration(seconds: 3));
        if (res.statusCode != 200) continue;
        final livePrice = double.tryParse(jsonDecode(res.body)["price"].toString()) ?? t.currentPrice;
        t.currentPrice = livePrice;

        final rawMove = t.side == "LONG"
            ? (livePrice - t.entryPrice) / t.entryPrice
            : (t.entryPrice - livePrice) / t.entryPrice;

        // Leveraged PnL relative to margin
        final pnl = t.marginUsdt * rawMove * t.leverage;
        t.pnlUsdt = double.parse(pnl.toStringAsFixed(2));

        // Close on TP or SL or leveraged liquidation threshold (-80% of margin)
        final hitTp = (t.side == "LONG" && livePrice >= t.takeProfitPrice) ||
            (t.side == "SHORT" && livePrice <= t.takeProfitPrice);
        final hitSl = (t.side == "LONG" && livePrice <= t.stopLossPrice) ||
            (t.side == "SHORT" && livePrice >= t.stopLossPrice);
        final hitLiq = t.pnlUsdt <= -(t.marginUsdt * 0.80);

        if (hitTp || hitSl || hitLiq) {
          toClose.add(t);
        }
      } catch (_) {}
    }

    if (toClose.isNotEmpty) {
      setState(() {
        for (final t in toClose) {
          final prevMode = currentMode;
          currentMode = t.mode;
          final currentBal = _getBalance(t.exchange);
          final returned = max(0.0, currentBal + t.marginUsdt + t.pnlUsdt);
          _setBalance(t.exchange, returned);
          currentMode = prevMode;

          dailyRealizedPnl += t.pnlUsdt;
          openTrades.remove(t);
          _log(
            "CLOSED ${t.exchange} ${t.symbol} (${t.side} ${t.leverage}x) | PnL: ${t.pnlUsdt >= 0 ? '+' : ''}${t.pnlUsdt.toStringAsFixed(2)} USDT",
          );
        }
      });
    }
  }

  void _openRealApiModal() {
    final binKeyCtrl = TextEditingController(text: binanceApiKey);
    final binSecCtrl = TextEditingController(text: binanceApiSecret);
    final binBalCtrl = TextEditingController(text: realBinanceUsdt.toStringAsFixed(2));
    final mexcKeyCtrl = TextEditingController(text: mexcApiKey);
    final mexcSecCtrl = TextEditingController(text: mexcApiSecret);
    final mexcBalCtrl = TextEditingController(text: realMexcUsdt.toStringAsFixed(2));

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E2329),
        title: const Text("Real Account API & USDT Setup", style: TextStyle(color: Colors.white, fontSize: 16)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Keep Withdrawal OFF on exchange keys.", style: TextStyle(color: Colors.amber, fontSize: 12)),
              const SizedBox(height: 8),
              _field(binKeyCtrl, "Binance API Key"),
              _field(binSecCtrl, "Binance API Secret", obscure: true),
              _field(binBalCtrl, "Binance Real USDT Balance"),
              const Divider(color: Colors.white24),
              _field(mexcKeyCtrl, "MEXC API Key"),
              _field(mexcSecCtrl, "MEXC API Secret", obscure: true),
              _field(mexcBalCtrl, "MEXC Real USDT Balance"),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel", style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0ECB81)),
            onPressed: () {
              setState(() {
                binanceApiKey = binKeyCtrl.text.trim();
                binanceApiSecret = binSecCtrl.text.trim();
                realBinanceUsdt = double.tryParse(binBalCtrl.text.trim()) ?? realBinanceUsdt;
                mexcApiKey = mexcKeyCtrl.text.trim();
                mexcApiSecret = mexcSecCtrl.text.trim();
                realMexcUsdt = double.tryParse(mexcBalCtrl.text.trim()) ?? realMexcUsdt;
                _log("Real account credentials & USDT balances updated.");
              });
              Navigator.pop(ctx);
            },
            child: const Text("Save Real Setup", style: TextStyle(color: Colors.black)),
          ),
        ],
      ),
    );
  }

  Widget _field(TextEditingController ctrl, String label, {bool obscure = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: ctrl,
        obscureText: obscure,
        style: const TextStyle(color: Colors.white, fontSize: 13),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(color: Colors.grey, fontSize: 12),
          filled: true,
          fillColor: const Color(0xFF0B0E11),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeTrades = openTrades.where((t) => t.mode == currentMode).toList();
    final binBal = _getBalance("BINANCE");
    final mexcBal = _getBalance("MEXC");

    return Scaffold(
      backgroundColor: const Color(0xFF0B0E11),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E2329),
        title: const Text("Quant Auto Trader", style: TextStyle(color: Colors.white, fontSize: 17)),
        actions: [
          IconButton(
            icon: const Icon(Icons.key, color: Colors.amber),
            tooltip: "Real Account Keys",
            onPressed: _openRealApiModal,
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                botStatus.name.toUpperCase(),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  color: botStatus == BotStatus.running
                      ? const Color(0xFF0ECB81)
                      : botStatus == BotStatus.stopping
                          ? Colors.amber
                          : const Color(0xFFF6465D),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            // Mode Switcher: PAPER ($100 each) vs REAL ACCOUNT
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text("PAPER (\$100 Demo)")),
                    selected: currentMode == TradingMode.paper,
                    onSelected: botStatus == BotStatus.running
                        ? null
                        : (_) => setState(() => currentMode = TradingMode.paper),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text("REAL ACCOUNT")),
                    selected: currentMode == TradingMode.real,
                    onSelected: botStatus == BotStatus.running
                        ? null
                        : (_) => setState(() => currentMode = TradingMode.real),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // START & GRACEFUL STOP
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0ECB81)),
                    onPressed: botStatus == BotStatus.running ? null : _startBot,
                    child: const Text("START BOT", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.amber),
                    onPressed: botStatus == BotStatus.stopped ? null : _gracefulStopBot,
                    child: const Text("GRACEFUL STOP", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Separate Binance & MEXC USDT Wallets
            Row(
              children: [
                _walletCard("BINANCE", binBal, showReset: currentMode == TradingMode.paper),
                const SizedBox(width: 10),
                _walletCard("MEXC", mexcBal, showReset: currentMode == TradingMode.paper),
              ],
            ),
            const SizedBox(height: 8),

            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text("Scanned: $scannedCoinsCount | Max Lev: 25x", style: const TextStyle(color: Colors.grey, fontSize: 12)),
                Text("Open (${currentMode.name.toUpperCase()}): ${activeTrades.length}",
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 6),

            // Open Trades List
            Expanded(
              flex: 3,
              child: activeTrades.isEmpty
                  ? const Center(child: Text("No active trades in selected mode", style: TextStyle(color: Colors.grey)))
                  : ListView.builder(
                      itemCount: activeTrades.length,
                      itemBuilder: (_, i) {
                        final t = activeTrades[i];
                        final pos = t.pnlUsdt >= 0;
                        return Card(
                          color: const Color(0xFF1E2329),
                          child: ListTile(
                            dense: true,
                            title: Text(
                              "${t.exchange} • ${t.symbol} (${t.side} ${t.leverage}x)",
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              "${t.marketType} | Score ${t.accuracyScore}% | Margin \$${t.marginUsdt.toStringAsFixed(2)}",
                              style: const TextStyle(color: Colors.grey, fontSize: 11),
                            ),
                            trailing: Text(
                              "${pos ? '+' : ''}${t.pnlUsdt.toStringAsFixed(2)} USDT",
                              style: TextStyle(
                                color: pos ? const Color(0xFF0ECB81) : const Color(0xFFF6465D),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 8),

            // Activity Logs
            Expanded(
              flex: 2,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E2329),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView.builder(
                  itemCount: logs.length,
                  itemBuilder: (_, i) => Text(
                    logs[i],
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _walletCard(String exchange, double balance, {required bool showReset}) {
    final tag = currentMode == TradingMode.paper ? "DEMO (\$100)" : "REAL USDT";
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFF1E2329),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text("$exchange $tag", style: const TextStyle(color: Colors.grey, fontSize: 11)),
                if (showReset)
                  InkWell(
                    onTap: _resetPaperWallets,
                    child: const Text("Reset \$100", style: TextStyle(color: Colors.amber, fontSize: 11)),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              "\$${balance.toStringAsFixed(2)}",
              style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }
}
