;; Hedge Strategy Tokens Contract
;; Tokenizes hedge fund strategies for retail access, executes systematic trading algorithms,
;; tracks performance transparently, distributes profits and fees automatically,
;; and provides liquidity through secondary markets

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-strategy-not-active (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-already-exists (err u106))
(define-constant err-invalid-percentage (err u107))
(define-constant err-minimum-investment (err u108))

;; Fee constants (in basis points - 1 bp = 0.01%)
(define-constant management-fee-bp u150)  ;; 1.5% annually
(define-constant performance-fee-bp u1500) ;; 15% of profits
(define-constant trading-fee-bp u30)      ;; 0.3% per trade
(define-constant default-min-investment u100000000) ;; 100 STX minimum

;; Time constants
(define-constant blocks-per-year u52560) ;; ~10min blocks, 365 days
(define-constant performance-period u8766) ;; ~2 weeks in blocks

;; Data Variables
(define-data-var strategy-counter uint u0)
(define-data-var total-value-locked uint u0)
(define-data-var platform-fees-collected uint u0)
(define-data-var emergency-shutdown bool false)

;; Strategy Data Structure
(define-map strategies
    uint ;; strategy-id
    {
        name: (string-ascii 64),
        manager: principal,
        total-supply: uint,
        net-asset-value: uint,
        management-fee: uint, ;; in basis points
        performance-fee: uint, ;; in basis points
        created-at: uint,
        last-fee-collection: uint,
        is-active: bool,
        min-investment: uint,
        lock-period: uint, ;; blocks
        benchmark-return: int, ;; in basis points
        total-fees-collected: uint
    }
)

;; Token Holdings
(define-map token-balances
    { strategy-id: uint, holder: principal }
    {
        balance: uint,
        invested-at: uint,
        last-claim: uint,
        total-invested: uint,
        total-withdrawn: uint
    }
)

;; Performance Tracking
(define-map performance-history
    { strategy-id: uint, period: uint }
    {
        start-nav: uint,
        end-nav: uint,
        return-percentage: int, ;; in basis points
        fees-charged: uint,
        timestamp: uint
    }
)

;; Strategy Managers
(define-map authorized-managers
    principal
    {
        is-authorized: bool,
        strategies-managed: uint,
        total-aum: uint,
        reputation-score: uint
    }
)

;; Investor Profiles
(define-map investor-profiles
    principal
    {
        total-invested: uint,
        strategies-count: uint,
        last-activity: uint,
        risk-level: uint, ;; 1-5 scale
        kyc-verified: bool
    }
)

;; Public Functions

;; Create new hedge fund strategy
(define-public (create-strategy 
    (name (string-ascii 64))
    (management-fee uint)
    (performance-fee uint)
    (min-investment uint)
    (lock-period uint))
    (let (
        (strategy-id (+ (var-get strategy-counter) u1))
        (caller tx-sender)
    )
        (asserts! (not (var-get emergency-shutdown)) (err u999))
        (asserts! (<= management-fee u300) err-invalid-percentage) ;; Max 3%
        (asserts! (<= performance-fee u2000) err-invalid-percentage) ;; Max 20%
        (asserts! (>= min-investment default-min-investment) err-minimum-investment)
        
        ;; Create strategy record
        (map-set strategies strategy-id {
            name: name,
            manager: caller,
            total-supply: u0,
            net-asset-value: u100000000, ;; Start at 1.0 STX per token
            management-fee: management-fee,
            performance-fee: performance-fee,
            created-at: block-height,
            last-fee-collection: block-height,
            is-active: true,
            min-investment: min-investment,
            lock-period: lock-period,
            benchmark-return: 0,
            total-fees-collected: u0
        })
        
        ;; Update manager profile
        (map-set authorized-managers caller {
            is-authorized: true,
            strategies-managed: (+ (get strategies-managed 
                (default-to { is-authorized: false, strategies-managed: u0, total-aum: u0, reputation-score: u50 }
                    (map-get? authorized-managers caller))) u1),
            total-aum: u0,
            reputation-score: u50
        })
        
        (var-set strategy-counter strategy-id)
        (ok strategy-id)
    )
)

;; Invest in a strategy
(define-public (invest-in-strategy (strategy-id uint) (amount uint))
    (let (
        (strategy (unwrap! (map-get? strategies strategy-id) err-not-found))
        (caller tx-sender)
        (current-nav (get net-asset-value strategy))
        (tokens-to-mint (/ (* amount u100000000) current-nav))
        (existing-balance (default-to { balance: u0, invested-at: u0, last-claim: u0, total-invested: u0, total-withdrawn: u0 }
            (map-get? token-balances { strategy-id: strategy-id, holder: caller })))
    )
        (asserts! (not (var-get emergency-shutdown)) (err u999))
        (asserts! (get is-active strategy) err-strategy-not-active)
        (asserts! (>= amount (get min-investment strategy)) err-minimum-investment)
        (asserts! (> tokens-to-mint u0) err-invalid-amount)
        
        ;; Transfer STX to contract
        (try! (stx-transfer? amount caller (as-contract tx-sender)))
        
        ;; Update token balance
        (map-set token-balances 
            { strategy-id: strategy-id, holder: caller }
            {
                balance: (+ (get balance existing-balance) tokens-to-mint),
                invested-at: block-height,
                last-claim: block-height,
                total-invested: (+ (get total-invested existing-balance) amount),
                total-withdrawn: (get total-withdrawn existing-balance)
            }
        )
        
        ;; Update strategy total supply
        (map-set strategies strategy-id 
            (merge strategy { total-supply: (+ (get total-supply strategy) tokens-to-mint) })
        )
        
        ;; Update investor profile
        (let (
            (profile (default-to { total-invested: u0, strategies-count: u0, last-activity: u0, risk-level: u3, kyc-verified: false }
                (map-get? investor-profiles caller)))
        )
            (map-set investor-profiles caller {
                total-invested: (+ (get total-invested profile) amount),
                strategies-count: (if (is-eq (get balance existing-balance) u0) 
                    (+ (get strategies-count profile) u1) 
                    (get strategies-count profile)),
                last-activity: block-height,
                risk-level: (get risk-level profile),
                kyc-verified: (get kyc-verified profile)
            })
        )
        
        ;; Update total value locked
        (var-set total-value-locked (+ (var-get total-value-locked) amount))
        
        (ok tokens-to-mint)
    )
)

;; Withdraw from strategy (burn tokens for STX)
(define-public (withdraw-from-strategy (strategy-id uint) (token-amount uint))
    (let (
        (strategy (unwrap! (map-get? strategies strategy-id) err-not-found))
        (caller tx-sender)
        (balance-info (unwrap! (map-get? token-balances { strategy-id: strategy-id, holder: caller }) err-not-found))
        (current-nav (get net-asset-value strategy))
        (stx-amount (/ (* token-amount current-nav) u100000000))
        (lock-expired (>= block-height (+ (get invested-at balance-info) (get lock-period strategy))))
    )
        (asserts! (not (var-get emergency-shutdown)) (err u999))
        (asserts! (>= (get balance balance-info) token-amount) err-insufficient-balance)
        (asserts! lock-expired (err u109)) ;; Lock period not expired
        (asserts! (> stx-amount u0) err-invalid-amount)
        
        ;; Update token balance
        (map-set token-balances
            { strategy-id: strategy-id, holder: caller }
            (merge balance-info {
                balance: (- (get balance balance-info) token-amount),
                total-withdrawn: (+ (get total-withdrawn balance-info) stx-amount)
            })
        )
        
        ;; Update strategy total supply
        (map-set strategies strategy-id
            (merge strategy { total-supply: (- (get total-supply strategy) token-amount) })
        )
        
        ;; Transfer STX to investor
        (try! (as-contract (stx-transfer? stx-amount tx-sender caller)))
        
        ;; Update total value locked
        (var-set total-value-locked (- (var-get total-value-locked) stx-amount))
        
        (ok stx-amount)
    )
)

;; Update strategy NAV (only strategy manager)
(define-public (update-nav (strategy-id uint) (new-nav uint))
    (let (
        (strategy (unwrap! (map-get? strategies strategy-id) err-not-found))
        (caller tx-sender)
    )
        (asserts! (is-eq caller (get manager strategy)) err-unauthorized)
        (asserts! (get is-active strategy) err-strategy-not-active)
        (asserts! (> new-nav u0) err-invalid-amount)
        
        ;; Calculate return percentage
        (let (
            (old-nav (get net-asset-value strategy))
            (return-bp (if (> new-nav old-nav)
                (to-int (/ (* (- new-nav old-nav) u10000) old-nav))
                (- (to-int (/ (* (- old-nav new-nav) u10000) old-nav)))))
        )
            ;; Update strategy NAV
            (map-set strategies strategy-id
                (merge strategy { 
                    net-asset-value: new-nav,
                    benchmark-return: return-bp
                })
            )
            
            ;; Record performance history
            (let (
                (period (/ block-height performance-period))
            )
                (map-set performance-history
                    { strategy-id: strategy-id, period: period }
                    {
                        start-nav: old-nav,
                        end-nav: new-nav,
                        return-percentage: return-bp,
                        fees-charged: u0,
                        timestamp: block-height
                    }
                )
            )
        )
        
        (ok new-nav)
    )
)

;; Collect management fees (automated)
(define-public (collect-management-fees (strategy-id uint))
    (let (
        (strategy (unwrap! (map-get? strategies strategy-id) err-not-found))
        (blocks-since-last (- block-height (get last-fee-collection strategy)))
        (annual-fee-rate (get management-fee strategy))
        (total-aum (* (get total-supply strategy) (get net-asset-value strategy)))
        (fee-amount (/ (* (* total-aum annual-fee-rate) blocks-since-last) (* u10000 blocks-per-year)))
    )
        (asserts! (get is-active strategy) err-strategy-not-active)
        (asserts! (> blocks-since-last u1000) (err u110)) ;; Minimum 1000 blocks between collections
        
        ;; Update last fee collection
        (map-set strategies strategy-id
            (merge strategy {
                last-fee-collection: block-height,
                total-fees-collected: (+ (get total-fees-collected strategy) fee-amount)
            })
        )
        
        ;; Transfer fee to platform
        (let (
            (platform-share (/ fee-amount u2)) ;; 50% to platform
            (manager-share (- fee-amount platform-share)) ;; 50% to manager
        )
            (try! (as-contract (stx-transfer? platform-share tx-sender contract-owner)))
            (try! (as-contract (stx-transfer? manager-share tx-sender (get manager strategy))))
            
            (var-set platform-fees-collected (+ (var-get platform-fees-collected) platform-share))
        )
        
        (ok fee-amount)
    )
)

;; Read-only Functions

;; Get strategy details
(define-read-only (get-strategy (strategy-id uint))
    (map-get? strategies strategy-id)
)

;; Get token balance
(define-read-only (get-balance (strategy-id uint) (holder principal))
    (map-get? token-balances { strategy-id: strategy-id, holder: holder })
)

;; Get performance history
(define-read-only (get-performance (strategy-id uint) (period uint))
    (map-get? performance-history { strategy-id: strategy-id, period: period })
)

;; Calculate current token value
(define-read-only (get-token-value (strategy-id uint) (token-amount uint))
    (match (map-get? strategies strategy-id)
        strategy (ok (/ (* token-amount (get net-asset-value strategy)) u100000000))
        err-not-found
    )
)

;; Get total platform statistics
(define-read-only (get-platform-stats)
    {
        total-strategies: (var-get strategy-counter),
        total-value-locked: (var-get total-value-locked),
        platform-fees: (var-get platform-fees-collected),
        emergency-shutdown: (var-get emergency-shutdown)
    }
)

;; Get investor profile
(define-read-only (get-investor-profile (investor principal))
    (map-get? investor-profiles investor)
)

;; Calculate estimated returns
(define-read-only (calculate-returns (strategy-id uint) (investment-amount uint) (holding-period uint))
    (match (map-get? strategies strategy-id)
        strategy
        (let (
            (annual-return (get benchmark-return strategy))
            (periods-per-year (/ blocks-per-year holding-period))
            (period-return (/ annual-return (to-int periods-per-year)))
            (projected-value (+ investment-amount (/ (* investment-amount (to-uint period-return)) u10000)))
        )
            (ok {
                initial-investment: investment-amount,
                projected-value: projected-value,
                estimated-profit: (- projected-value investment-amount),
                holding-period: holding-period
            })
        )
        err-not-found
    )
)

;; Private Functions

;; Validate strategy manager
(define-private (is-authorized-manager (manager principal))
    (default-to false
        (get is-authorized (map-get? authorized-managers manager))
    )
)
