// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// The three ERC-20 calls the vault makes.
interface IERC20 {
    function decimals() external view returns (uint8);
    function balanceOf(address account) external view returns (uint256);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}
