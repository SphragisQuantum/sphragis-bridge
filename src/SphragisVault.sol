// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "./IERC20.sol";

/// Takes $SPHR with a Sphragis address and never gives it back: no owner, no withdraw, no upgrade.
/// Each Deposit is paid out on Sphragis as a release from the reserve (2 $SPHR -> 1 coin).
contract SphragisVault {
    IERC20 public immutable token;
    uint256 public immutable minimum;
    uint256 public immutable maximum;
    uint256 public immutable daily;
    uint256 public immutable cap;
    uint256 public immutable closes;

    bool private locked;
    uint256 private total; // everything ever received, held under `cap`
    mapping(uint256 => uint256) private received; // received in each UTC day (block.timestamp / 1 days), held under `daily`

    /// The lowest release fee, in Sphragis units: node/chain/rules.js minFee(FORMS[5].size) = 33,589 bytes x 10,000 / 1,000,
    /// rounded up. `minimum` must give more than this, so every deposit's release pays its fee and still pays out.
    uint256 private constant LOWEST_FEE = 335_890;

    /// `to` is the 32 bytes of the Sphragis address; `amount` is what the vault's balance grew by.
    event Deposit(address indexed from, bytes32 indexed to, uint256 amount);

    constructor(address token_, uint256 minimum_, uint256 maximum_, uint256 daily_, uint256 cap_, uint256 closes_) {
        require(
            token_.code.length > 0 && minimum_ > 0 && minimum_ <= maximum_ && maximum_ <= daily_ && daily_ <= cap_,
            "settings"
        );
        // forge-lint: disable-next-line(block-timestamp)
        require(closes_ > block.timestamp, "settings");
        // the units a deposit gives: amount x 10^8 / (2 x 10^decimals), as node/chain/bridge.js unitsFor
        require(minimum_ * 1e8 / (2 * 10 ** IERC20(token_).decimals()) > LOWEST_FEE, "minimum under the fee");
        token = IERC20(token_);
        minimum = minimum_;
        maximum = maximum_;
        daily = daily_;
        cap = cap_;
        closes = closes_;
    }

    function deposit(uint256 amount, bytes32 to) external {
        // a validator's few seconds of drift around a 700-day deadline don't matter
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp <= closes, "closed");
        require(to != bytes32(0), "no address");
        require(!locked, "reentered");
        locked = true;
        uint256 before = token.balanceOf(address(this));
        // `locked` guards the re-entry the lint sees: a nested deposit reverts
        // forge-lint: disable-next-line(reentrancy-no-eth)
        require(token.transferFrom(msg.sender, address(this), amount), "transfer failed");
        uint256 arrived = token.balanceOf(address(this)) - before;
        // the limits hold for what arrived, so a fee-on-transfer token can't slip past them
        require(arrived >= minimum, "below minimum");
        // one deposit is one release, which must fit the reserve's daily limit; all of them its cap
        require(arrived <= maximum, "above maximum");
        total += arrived;
        require(total <= cap, "over cap");
        // the reserve releases at most 2,000,000 coins a day: taking more a day would lock some $SPHR for good
        // a validator's few seconds of drift at midnight UTC only move a deposit into the next day's limit
        // forge-lint: disable-next-line(block-timestamp)
        uint256 day = block.timestamp / 1 days;
        received[day] += arrived;
        // forge-lint: disable-next-line(block-timestamp)
        require(received[day] <= daily, "over daily limit");
        locked = false;
        // forge-lint: disable-next-line(reentrancy-events)
        emit Deposit(msg.sender, to, arrived);
    }
}
